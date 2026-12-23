#!/usr/bin/env python3
"""Cazavídeos para macOS: la ventana. Lo demás (enlaces, calidad, cola) está en nucleo.py."""
import ctypes
import ctypes.util
import os
import re
import subprocess
import sys
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, font as tkfont, messagebox, ttk

import nucleo
from nucleo import CALIDADES, ES_MAC, SITIOS, Cola, faltan, reconocer, separar_pegados, texto_bytes, ultimos_videos

NOMBRE = 'Cazavídeos'
# Todos los colores van puestos a mano: si no, con el modo oscuro de macOS saldrían
# textos claros sobre fondos claros.
CABECERA, PESTANA, FONDO, BLANCO = '#1E293B', '#334155', '#F3F4F6', '#FFFFFF'
TEXTO, SUAVE, BORDE, AZUL, AZUL_OSCURO = '#111827', '#6B7280', '#D1D5DB', '#2563EB', '#1D4ED8'
VERDE, ROJO, AMBAR = '#15803D', '#B91C1C', '#B45309'
BARRAS = {'Listo': '#22C55E', 'En pausa': '#F59E0B', 'Error': '#EF4444', 'Cancelado': '#9CA3AF'}
TECLA = 'Command' if ES_MAC else 'Control'
SIGNO = '⌘' if ES_MAC else 'Ctrl+'


def enlaces_en_texto(grupos):
    """[('YouTube', 2), ('Twitch', 1)] -> "3 enlaces: 2 de YouTube y 1 de Twitch."."""
    total = sum(n for _, n in grupos)
    if len(grupos) == 1:
        return f"{total} {'enlace' if total == 1 else 'enlaces'} de {grupos[0][0]}."
    partes = [f'{n} de {nombre}' for nombre, n in grupos]
    return f"{total} enlaces: {', '.join(partes[:-1])} y {partes[-1]}."


class BotonAzul(tk.Label):
    """macOS no deja pintar sus botones, así que el principal es un texto con fondo."""

    def __init__(self, padre, texto, orden, letra):
        super().__init__(padre, text=texto, bg=AZUL, fg=BLANCO, font=letra, padx=26, pady=7, cursor='hand2', takefocus=1,
                         highlightthickness=2, highlightbackground=FONDO, highlightcolor='#93C5FD')
        self.bind('<ButtonRelease-1>', lambda e: orden())
        self.bind('<space>', lambda e: orden())
        self.bind('<Return>', lambda e: orden())
        self.bind('<Enter>', lambda e: self.config(bg=AZUL_OSCURO))
        self.bind('<Leave>', lambda e: self.config(bg=AZUL))


class Pestana(tk.Frame):
    def __init__(self, padre, nombre, detalle, color, orden, letras):
        super().__init__(padre, bg=PESTANA, cursor='hand2')
        self.color = color
        self.banda = tk.Frame(self, bg=color, width=6)
        self.banda.pack(side='left', fill='y')
        self.textos = [tk.Label(self, text=nombre, bg=PESTANA, fg=BLANCO, font=letras['pestana'], anchor='w')]
        if detalle:
            self.textos.append(tk.Label(self, text=detalle, bg=PESTANA, fg='#CBD5E1', font=letras['pequena'],
                                        anchor='w', justify='left', wraplength=140))
        for i, t in enumerate(self.textos):
            t.pack(fill='x', padx=(10, 6), pady=(7 if i == 0 else 0, 7 if t is self.textos[-1] else 0))
        for w in (self, self.banda, *self.textos):
            w.bind('<Button-1>', lambda e: orden(nombre))

    def elegir(self, si):
        fondo = FONDO if si else PESTANA
        self.config(bg=fondo)
        self.textos[0].config(bg=fondo, fg=TEXTO if si else BLANCO)
        for t in self.textos[1:]:
            t.config(bg=fondo, fg=SUAVE if si else '#CBD5E1')


class Ventana:
    def __init__(self, raiz):
        self.raiz = raiz
        self.ajustes = nucleo.leer_ajustes()
        self.sitio = None          # None es Inicio, que reconoce todos los sitios.
        self.barras = {}           # Dibujos de la barra de progreso, para no repetirlos.
        self.pintadas = {}         # Lo que ya se ve de cada fila, para no volver a pintarlo.
        self.filas = {}            # Fila de la tabla -> descarga.
        self.cola = Cola(self.ajustes['a_la_vez'], self.anotar, self.avisar)

        raiz.title(NOMBRE)
        raiz.configure(bg=FONDO)
        raiz.minsize(1000, 660)
        ancho, alto = map(int, (self.ajustes['ventana'] or '1160x760').split('x'))
        raiz.geometry(f'{min(ancho, raiz.winfo_screenwidth())}x{min(alto, raiz.winfo_screenheight() - 80)}')
        if ES_MAC:
            self._aspecto_claro()
        self._letras()
        self._estilos()
        self._cabecera()
        self._pestanas()
        self._pagina()
        self._teclas()
        self.elegir('Inicio')
        self.mirar_ultimos()
        self.pintar()
        raiz.protocol('WM_DELETE_WINDOW', self.cerrar)
        self.reloj = raiz.after(150, self.paso)

    # --- Aspecto ---

    def _aspecto_claro(self):
        # La orden cambió de sitio entre Tk 8.6 y Tk 9.
        for orden in (('wm', 'attributes', '.', '-appearance', 'aqua'),
                      ('::tk::unsupported::MacWindowStyle', 'appearance', '.', 'aqua')):
            try:
                self.raiz.tk.call(*orden)
                return
            except tk.TclError:
                pass

    def _letras(self):
        familia = tkfont.nametofont('TkDefaultFont').actual('family')
        # En negativo son píxeles: 13 es la letra normal de macOS, y en puntos Tk 9 la agranda.
        base, signo = (13, -1) if ES_MAC else (10, 1)
        self.letras = {nombre: tkfont.Font(family=familia, size=signo * (base + mas), weight=peso) for nombre, mas, peso in (
            ('normal', 0, 'normal'), ('pequena', -2, 'normal'), ('fuerte', 0, 'bold'), ('pestana', 1, 'bold'), ('titulo', 9, 'bold'))}

    def _estilos(self):
        e = ttk.Style(self.raiz)
        e.configure('Lista.Treeview', background=BLANCO, fieldbackground=BLANCO, foreground=TEXTO,
                    font=self.letras['normal'], rowheight=30, borderwidth=0)
        e.map('Lista.Treeview', background=[('selected', '#DBEAFE')], foreground=[('selected', TEXTO)])
        e.configure('Lista.Treeview.Item', padding=(4, 0))
        e.configure('Lista.Treeview.Heading', font=self.letras['fuerte'], foreground=SUAVE)
        # Sin la flecha de abrir y cerrar ramas: aquí ninguna fila tiene otras dentro.
        e.layout('Lista.Treeview.Item', [('Treeitem.padding', {'sticky': 'nswe', 'children': [
            ('Treeitem.image', {'side': 'left', 'sticky': ''}), ('Treeitem.text', {'side': 'left', 'sticky': ''})]})])

    def _texto(self, padre, texto='', letra='normal', color=TEXTO, **mas):
        return tk.Label(padre, text=texto, font=self.letras[letra], fg=color, bg=padre['bg'], **mas)

    def _cabecera(self):
        c = tk.Frame(self.raiz, bg=CABECERA, height=54)
        c.pack(side='top', fill='x')
        c.pack_propagate(False)
        try:
            self.icono = tk.PhotoImage(master=self.raiz, file=str(Path(__file__).with_name('icono.png')))
            self.raiz.iconphoto(True, self.icono)
            self.icono_mini = self.icono.subsample(8)
            tk.Label(c, image=self.icono_mini, bg=CABECERA).pack(side='left', padx=(18, 10))
        except tk.TclError:
            pass
        self._texto(c, NOMBRE, 'pestana', BLANCO).pack(side='left')

    def _pestanas(self):
        lateral = tk.Frame(self.raiz, bg=CABECERA, width=178)
        lateral.pack(side='right', fill='y')
        lateral.pack_propagate(False)
        self.pestanas = {'Inicio': Pestana(lateral, 'Inicio', '', AZUL, self.elegir, self.letras)}
        for s in SITIOS.values():
            self.pestanas[s.nombre] = Pestana(lateral, s.nombre, s.detalle, s.color, self.elegir, self.letras)
        for nombre, p in self.pestanas.items():
            p.pack(fill='x', padx=(0, 14), pady=(10 if nombre == 'Inicio' else 0, 8))

    def _pagina(self):
        p = tk.Frame(self.raiz, bg=FONDO)
        p.pack(side='left', fill='both', expand=True, padx=22, pady=(18, 16))
        self.titulo = self._texto(p, letra='titulo')
        self.titulo.pack()
        self.subtitulo = self._texto(p, letra='pequena', color=SUAVE)
        self.subtitulo.pack(pady=(2, 10))

        marco = tk.Frame(p, bg='#93C5FD')
        marco.pack(fill='x')
        self.caja = tk.Text(marco, height=4, wrap='none', font=self.letras['normal'], bg=BLANCO, fg=TEXTO,
                            insertbackground=TEXTO, selectbackground='#BFDBFE', selectforeground=TEXTO,
                            relief='flat', bd=0, highlightthickness=0, padx=10, pady=8, undo=True)
        self.caja.pack(fill='x', padx=2, pady=2)
        self.hueco = tk.Label(self.caja, text=f'Pega aquí tus enlaces ({SIGNO}V), uno por línea.', bg=BLANCO, fg=SUAVE,
                              font=self.letras['normal'], cursor='xterm', bd=0, padx=0, pady=0)
        self.hueco.bind('<Button-1>', lambda e: self.caja.focus_set())
        self.pista = self._texto(p, letra='pequena', color=SUAVE, anchor='w')
        self.pista.pack(fill='x', pady=(4, 6))

        # La carpeta va en su propia línea: en un Mac los botones ocupan más y no cabría todo.
        f = tk.Frame(p, bg=FONDO)
        f.pack(fill='x', pady=(0, 8))
        self._texto(f, 'Guardar en', color=SUAVE).pack(side='left')
        self.carpeta = tk.StringVar(master=self.raiz, value=self.ajustes['carpeta'])
        self.de_carpeta = [ttk.Button(f, text='Abrir', command=self.abrir_carpeta),
                           ttk.Button(f, text='Cambiar', command=self.elegir_carpeta)]
        for b in self.de_carpeta:
            b.pack(side='right', padx=(4, 0))
        self.cuadro_carpeta = tk.Entry(f, textvariable=self.carpeta, state='readonly', readonlybackground=BLANCO, fg=TEXTO,
                                       relief='flat', font=self.letras['normal'], highlightthickness=1, highlightbackground=BORDE)
        self.cuadro_carpeta.pack(side='left', fill='x', expand=True, padx=(6, 4), ipady=3)

        f = tk.Frame(p, bg=FONDO)
        f.pack(fill='x')
        self._texto(f, 'Calidad', color=SUAVE).pack(side='left')
        self.calidad = ttk.Combobox(f, values=list(CALIDADES), state='readonly', width=12, font=self.letras['normal'])
        self.calidad.set(self.ajustes['calidad'])
        self.calidad.pack(side='left', padx=(6, 12))
        self._texto(f, 'A la vez', color=SUAVE).pack(side='left')
        self.a_la_vez = ttk.Combobox(f, values=[1, 2, 3, 4], state='readonly', width=2, font=self.letras['normal'])
        self.a_la_vez.set(self.cola.a_la_vez)
        self.a_la_vez.pack(side='left', padx=(6, 12))
        for c in (self.calidad, self.a_la_vez):
            c.bind('<<ComboboxSelected>>', self._cambia_opcion)
        BotonAzul(f, 'Descargar', self.descargar, self.letras['fuerte']).pack(side='right', padx=(10, 0))

        f = tk.Frame(p, bg=FONDO)
        f.pack(fill='x', pady=(12, 6))
        self.botones = {}
        for nombre in ('Quitar', 'Cancelar', 'Reanudar', 'Pausar'):
            orden = self.quitar if nombre == 'Quitar' else lambda a=nombre: self.hacer(a)
            self.botones[nombre] = ttk.Button(f, text=nombre, command=orden)
        self.botones['Quitar'].config(text='Quitar terminadas')
        # El resumen va en su propia línea: al lado, uno largo taparía los botones.
        self.resumen = self._texto(p, letra='pequena', color=SUAVE, anchor='w')
        self.rotulo = self._texto(f, letra='fuerte')
        self.rotulo.pack(side='left')

        # El registro se reserva abajo antes que la tabla, para que esta ocupe lo que quede.
        self.pie = tk.Frame(p, bg=FONDO)
        self.pie.pack(side='bottom', fill='x')
        self.detalles = self._texto(self.pie, '▸ Ver detalles', 'pequena', AZUL, cursor='hand2')
        self.detalles.pack(anchor='w', pady=(6, 0))
        self.detalles.bind('<Button-1>', lambda e: self.ver_detalles())
        self.log = tk.Text(self.pie, height=6, wrap='word', state='disabled', bg=BLANCO, fg=SUAVE, relief='flat',
                           font=self.letras['pequena'], highlightthickness=1, highlightbackground=BORDE, padx=8, pady=6)

        self.zona = tk.Frame(p, bg=BORDE)
        self.zona.pack(fill='both', expand=True)
        # De cada columna se da lo más largo que puede salir; la que no lo lleva ocupa el resto.
        self.lista = self._tabla(('sitio', 'Sitio', 'Archive.org'), ('video', 'Vídeo', ''), ('calidad', 'Calidad', '1080p'),
                                 ('estado', 'Estado', 'Bajando sonido'), ('tamano', 'Tamaño', '~999,9 MB'),
                                 ('velocidad', 'Velocidad', '99,9 MB/s'), ('queda', 'Queda', '00:00:00'),
                                 primera=('Progreso', '100 %'))
        self.lista.column('#0', width=self.lista.column('#0', 'width') + 74)  # Sitio para la barra.
        self.ultimos = self._tabla(('tamano', 'Tamaño', '~999,9 MB'), ('fecha', 'Fecha', '00/00/0000 00:00'),
                                   primera=('Vídeo', ''))
        self.vacio = tk.Label(self.zona, text='Todavía no hay ninguno.\nCuando descargues un vídeo, saldrá aquí.',
                              bg=BLANCO, fg=SUAVE, font=self.letras['normal'])
        self.lista.bind('<<TreeviewSelect>>', lambda e: self.mirar_botones())
        self.lista.bind('<Double-1>', self._abrir_fila)
        self.ultimos.bind('<Double-1>', lambda e: [abrir(i) for i in self.ultimos.selection()[:1]])
        self.menu = tk.Menu(self.raiz, tearoff=0)
        # En un Mac el botón derecho es el 2 o el 3 según la versión de Tk, y también vale Control + clic.
        for b in ('<Button-2>', '<Button-3>', '<Control-Button-1>'):
            self.lista.bind(b, self._abrir_menu)

    def _tabla(self, *columnas, primera):
        t = ttk.Treeview(self.zona, style='Lista.Treeview', columns=[c[0] for c in columnas], selectmode='extended')
        for id_, texto, largo in (('#0', *primera), *columnas):
            ancho = max(self.letras['fuerte'].measure(texto), self.letras['normal'].measure(largo)) + 16
            t.heading(id_, text=texto, anchor='w')
            t.column(id_, width=ancho if largo else 170, minwidth=ancho if largo else 90, stretch=not largo, anchor='w')
        # La columna sin medida ocupa lo que dejan las demás: Tk la agranda, pero no la encoge.
        libre = next(id_ for id_, _, largo in (('#0', *primera), *columnas) if not largo)
        fijas = [id_ for id_, *_ in (('#0',), *columnas) if id_ != libre]
        t.bind('<Configure>', lambda e: t.column(libre, width=max(90, e.width - 4 - sum(t.column(c, 'width') for c in fijas))))
        barra = ttk.Scrollbar(t, command=t.yview)
        t.configure(yscrollcommand=lambda a, b: barra.place_forget() if float(a) <= 0 and float(b) >= 1
                    else (barra.set(a, b), barra.place(relx=1, rely=0, relheight=1, anchor='ne')))
        return t

    def _barra(self, estado, progreso):
        ancho, color = 84, BARRAS.get(estado, '#3B82F6')
        lleno = round(ancho * min(100.0, progreso) / 100)
        if (color, lleno) not in self.barras:
            img = tk.PhotoImage(master=self.raiz, width=ancho + 6, height=10)
            img.put('#E5E7EB', to=(0, 0, ancho, 10))
            if lleno:
                img.put(color, to=(0, 0, lleno, 10))
            self.barras[color, lleno] = img
        return self.barras[color, lleno]

    def _teclas(self):
        self.caja.bind('<<Modified>>', self._cambia_caja)
        self.caja.bind(f'<{TECLA}-Return>', lambda e: (self.descargar(), 'break')[1])
        self.raiz.bind(f'<{TECLA}-v>', self._pegar_fuera)
        for i, nombre in enumerate(self.pestanas, 1):
            self.raiz.bind(f'<{TECLA}-Key-{i}>', lambda e, n=nombre: self.elegir(n))
        self.lista.bind('<Escape>', lambda e: self.lista.selection_set())
        self.lista.bind('<BackSpace>', lambda e: self.quitar())
        self.lista.bind('<Delete>', lambda e: self.quitar())
        if ES_MAC:
            self.raiz.createcommand('::tk::mac::Quit', self.cerrar)
            self.raiz.createcommand('::tk::mac::ReopenApplication', self.raiz.deiconify)

    # --- Enlaces ---

    def elegir(self, nombre):
        # Las descargas en marcha siguen: solo cambia de qué sitio se aceptan enlaces.
        self.sitio = SITIOS.get(nombre)
        for n, p in self.pestanas.items():
            p.elegir(n == nombre)
        if self.sitio:
            self.titulo.config(text=f'Enlaces de {nombre}')
            self.subtitulo.config(text=f'{self.sitio.detalle}. Los de otros sitios, en su pestaña o en Inicio.')
        else:
            self.titulo.config(text='¿Qué quieres descargar?')
            self.subtitulo.config(text='Pega uno o varios enlaces, aunque sean de sitios distintos: el programa los reconoce.')
        self.mirar_pista()
        self.caja.focus_set()

    def texto(self):
        return self.caja.get('1.0', 'end-1c')

    def poner_texto(self, texto):
        self.caja.delete('1.0', 'end')
        self.caja.insert('1.0', texto)
        self.caja.see('end')

    def _cambia_caja(self, _=None):
        if not self.caja.edit_modified():
            return
        bien = separar_pegados(self.texto())
        if bien != self.texto():
            self.poner_texto(bien)
        self.caja.edit_modified(False)
        self.mirar_pista()

    def _pegar_fuera(self, _=None):
        # ⌘V con el cursor en otra parte también pega en el cuadro.
        if self.raiz.focus_get() is self.caja:
            return
        try:
            texto = self.raiz.clipboard_get().strip()
        except tk.TclError:
            return
        antes = self.texto().rstrip()
        self.poner_texto(f'{antes}\n{texto}' if antes else texto)
        self.caja.focus_set()

    def _pista(self, texto, color=SUAVE):
        self.pista.config(text=texto, fg=color)

    def mirar_pista(self):
        # Debajo del cuadro se dice de qué sitios son los enlaces, según se pegan.
        texto = self.texto()
        if texto:
            self.hueco.place_forget()
        else:
            self.hueco.place(x=0, y=0)
        nombres = list(SITIOS)
        if not texto.strip():
            self._pista(f'Sirven enlaces de {self.sitio.nombre}.' if self.sitio
                        else f"Sirven enlaces de {', '.join(nombres[:-1])} y {nombres[-1]}.")
            return
        buenos, raros = reconocer(texto, self.sitio)
        if not buenos:
            otros = reconocer(texto)[0]
            self._pista(f'Es de {otros[0][0].nombre}, no de {self.sitio.nombre}: elige su pestaña a la derecha.' if otros
                        else 'Eso no es un enlace a un vídeo de los sitios de la derecha.', ROJO)
            return
        grupos = {}
        for s, _ in buenos:
            grupos[s.nombre] = grupos.get(s.nombre, 0) + 1
        frase = enlaces_en_texto(list(grupos.items()))
        if raros and self.sitio:
            frase += f" Hay {len(raros)} que no {'es' if len(raros) == 1 else 'son'} de {self.sitio.nombre}."
        elif raros:
            frase += ' Hay 1 que no se reconoce.' if len(raros) == 1 else f' Hay {len(raros)} que no se reconocen.'
        self._pista(frase, VERDE)

    def descargar(self):
        # Lo que no se reconoce se queda en el cuadro para corregirlo.
        buenos, raros = reconocer(self.texto(), self.sitio)
        self.caja.focus_set()
        if not buenos:
            if not self.texto().strip():
                self._pista('Pega primero un enlace en el cuadro.', ROJO)
            return
        for s in {s.nombre: s for s, _ in buenos}.values():
            if faltan(s):
                messagebox.showwarning('Faltan programas', f"Para {s.nombre} falta {', '.join(faltan(s))}.\n\n"
                                       'Vuelve a ejecutar instalar.sh.', parent=self.raiz)
                return
        carpeta = self.carpeta.get()
        if not os.path.isdir(carpeta):
            messagebox.showwarning('Carpeta no válida', 'La carpeta de destino no existe. Elige otra.', parent=self.raiz)
            return
        n = sum(self.cola.anadir(s, e, carpeta, CALIDADES[self.calidad.get()]) is not None for s, e in buenos)
        self.poner_texto('\n'.join(raros))
        self.caja.edit_modified(False)
        self.mirar_pista()
        if not raros:
            self._pista('Ya estaba en la lista de abajo.' if n == 0 else '1 enlace añadido a la lista.' if n == 1
                        else f'{n} enlaces añadidos a la lista.', VERDE if n else AMBAR)
        self.pintar()

    # --- Carpeta y opciones ---

    def _cambia_opcion(self, e):
        self.cola.a_la_vez = int(self.a_la_vez.get())
        e.widget.selection_clear()
        self.guardar()

    def elegir_carpeta(self):
        # Vale para los enlaces que se añadan después: los de la lista ya tienen la suya.
        nueva = filedialog.askdirectory(parent=self.raiz, initialdir=self.carpeta.get(), mustexist=True,
                                        title='Elige dónde guardar los vídeos')
        if nueva:
            self.carpeta.set(nueva)
            self.guardar()
            self.mirar_ultimos()

    def abrir_carpeta(self):
        if os.path.isdir(self.carpeta.get()):
            abrir(self.carpeta.get())

    def guardar(self):
        nucleo.guardar_ajustes({'carpeta': self.carpeta.get(), 'calidad': self.calidad.get(), 'a_la_vez': self.cola.a_la_vez,
                                'ventana': self.raiz.geometry().split('+')[0]})

    # --- Lista ---

    def seleccion(self):
        return [self.filas[i] for i in self.lista.selection() if i in self.filas]

    def hacer(self, accion):
        self.cola.hacer(accion, self.seleccion())
        self.pintar()

    def quitar(self):
        self.cola.quitar(self.seleccion())
        self.pintar()

    def mirar_botones(self):
        # Los botones dicen a qué afectan y se apagan cuando no hay nada que hacer.
        sel = self.seleccion()
        for accion in ('Pausar', 'Reanudar', 'Cancelar'):
            lista = self.cola.objetivo(accion, sel)
            nombre = accion
            if accion == 'Reanudar' and lista and not any(d.estado == 'En pausa' for d in lista):
                nombre = 'Reintentar'
            self.botones[accion].config(text=nombre if sel else f'{nombre} todo', state='normal' if lista else 'disabled')
        self.botones['Quitar'].config(state='normal' if self.cola.en(*nucleo.ACABADAS) else 'disabled')

    def pintar(self):
        vistas = {d: i for i, d in self.filas.items()}
        for d in [d for d in vistas if d not in self.cola.descargas]:
            self.lista.delete(vistas[d])
            del self.filas[vistas[d]], self.pintadas[vistas[d]]
        for d in self.cola.descargas:
            datos = (d.sitio, d.titulo, d.calidad, d.texto_estado, d.tamano, d.velocidad, d.queda)
            ahora = (datos, d.estado, round(d.progreso))
            i = vistas.get(d)
            if i is None:
                i = self.lista.insert('', 'end')
                self.filas[i] = d
            if self.pintadas.get(i) != ahora:
                self.lista.item(i, values=datos, image=self._barra(d.estado, d.progreso), text=f'{d.progreso:.0f} %')
                self.pintadas[i] = ahora
        self._elegir_tabla(bool(self.cola.descargas))
        self.resumen.config(text=self._resumen())
        self.mirar_botones()
        p = self.cola.progreso_lote()
        titulo = f'{p:.0f} % · {NOMBRE}' if p is not None else f'En pausa · {NOMBRE}' if self.cola.en('En pausa') else NOMBRE
        if self.raiz.title() != titulo:
            self.raiz.title(titulo)

    def _resumen(self):
        partes = []
        for estado, uno, varios in (('Buscando',) + ('buscando',) * 2, ('Descargando',) + ('descargando',) * 2,
                                    ('En cola',) + ('en cola',) * 2, ('En pausa',) + ('en pausa',) * 2,
                                    ('Listo', 'terminada', 'terminadas'), ('Error',) + ('con error',) * 2,
                                    ('Cancelado', 'cancelada', 'canceladas')):
            n = len(self.cola.en(estado))
            if n:
                partes.append(f'{n} {uno if n == 1 else varios}')
        return '  ·  '.join(partes)

    def _elegir_tabla(self, hay):
        # Se ven las descargas o, mientras no hay ninguna, los últimos vídeos.
        ver = self.lista if hay else self.ultimos if self.ultimos.get_children() else self.vacio
        if ver.winfo_manager():
            return
        for w in (self.lista, self.ultimos, self.vacio, self.resumen):
            w.pack_forget()
        ver.pack(fill='both', expand=True, padx=1, pady=1)
        if hay:
            self.resumen.pack(fill='x', pady=(0, 4), before=self.zona)
        self.rotulo.config(text='Descargas' if hay else 'Últimos vídeos descargados')
        for b in self.botones.values():
            b.pack(side='right', padx=(6, 0)) if hay else b.pack_forget()

    def mirar_ultimos(self):
        self.ultimos.delete(*self.ultimos.get_children())
        for fecha, bytes_, ruta in ultimos_videos(self.carpeta.get()):
            nombre = re.sub(r'\s*\[[^\[\]]+\]$', '', Path(ruta).stem)
            self.ultimos.insert('', 'end', iid=ruta, text=f' {nombre}', values=(texto_bytes(bytes_), fecha_corta(fecha)))
        self._elegir_tabla(bool(self.cola.descargas))

    def _abrir_fila(self, e):
        d = self.filas.get(self.lista.identify_row(e.y))
        if d and d.estado == 'Listo' and os.path.isfile(d.archivo):
            abrir(d.archivo)

    def _abrir_menu(self, e):
        i = self.lista.identify_row(e.y)
        if not i:
            return None
        # Selecciona la fila, salvo si ya forma parte de la selección.
        if i not in self.lista.selection():
            self.lista.selection_set(i)
        sel = self.seleccion()
        hecho = len(sel) == 1 and sel[0].estado == 'Listo' and os.path.isfile(sel[0].archivo)
        m = self.menu
        m.delete(0, 'end')

        def punto(texto, orden, si):
            m.add_command(label=texto, command=orden, state='normal' if si else 'disabled')
        punto('Abrir vídeo', lambda: abrir(sel[0].archivo), hecho)
        punto('Mostrar en el Finder' if ES_MAC else 'Mostrar en la carpeta', lambda: mostrar(sel[0].archivo), hecho)
        punto('Copiar enlace', lambda: self._copiar('\n'.join(d.url for d in sel)), True)
        m.add_separator()
        for a in ('Pausar', 'Reanudar', 'Cancelar'):
            punto(a, lambda a=a: self.hacer(a), self.cola.objetivo(a, sel))
        punto('Quitar de la lista', self.quitar, any(d.estado in nucleo.ACABADAS for d in sel))
        if len(sel) == 1 and sel[0].motivo:
            m.add_separator()
            punto('Ver el motivo del error', lambda: messagebox.showinfo('Motivo del error', sel[0].motivo, parent=self.raiz), True)
        m.tk_popup(e.x_root, e.y_root)
        return 'break'

    def _copiar(self, texto):
        self.raiz.clipboard_clear()
        self.raiz.clipboard_append(texto)

    # --- Registro, avisos y cierre ---

    def ver_detalles(self):
        if self.log.winfo_manager():
            self.log.pack_forget()
            self.detalles.config(text='▸ Ver detalles')
        else:
            self.log.pack(fill='x', pady=(4, 0))
            self.detalles.config(text='▾ Ocultar detalles')

    def anotar(self, linea):
        self.log.config(state='normal')
        self.log.insert('end', linea + '\n')
        self.log.config(state='disabled')
        self.log.see('end')

    def avisar(self, listas, errores):
        self.mirar_ultimos()
        texto = '1 vídeo descargado' if listas == 1 else f'{listas} vídeos descargados'
        if errores:
            texto += f' y {errores} con error'
        if ES_MAC:
            # El texto va como dato aparte, no dentro de la orden.
            subprocess.Popen(['osascript', '-e', 'on run a', '-e', 'display notification (item 1 of a) with title (item 2 of a)',
                              '-e', 'end run', f'{texto}.', NOMBRE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def paso(self):
        try:
            self.cola.paso()
            self.pintar()
        finally:
            self.reloj = self.raiz.after(150, self.paso)

    def cerrar(self):
        n = len(self.cola.en(*nucleo.VIVAS, 'En pausa'))
        if n and not messagebox.askyesno('Descargas sin terminar', f'Hay {n} sin terminar. ¿Cerrar de todos modos?\n\n'
                                         'La lista no se guarda, pero lo bajado se queda en la carpeta: si vuelves a pegar el mismo '
                                         'enlace con la misma calidad, normalmente seguirá por donde iba.', parent=self.raiz):
            return
        self.guardar()
        self.raiz.after_cancel(self.reloj)
        self.cola.cerrar()
        self.raiz.destroy()


def fecha_corta(segundos):
    from datetime import datetime
    return datetime.fromtimestamp(segundos).strftime('%d/%m/%Y %H:%M')


def abrir(ruta):
    if ES_MAC:
        subprocess.Popen(['open', ruta])
    elif nucleo.ES_WINDOWS:
        os.startfile(ruta)


def mostrar(ruta):
    if ES_MAC:
        subprocess.Popen(['open', '-R', ruta])
    elif nucleo.ES_WINDOWS:
        subprocess.Popen(['explorer', f'/select,{ruta}'])


def poner_nombre_en_el_menu():
    """Sin esto, la barra de menús de macOS dice "Python". Hay que hacerlo antes de abrir la ventana."""
    objc = ctypes.CDLL(ctypes.util.find_library('objc'))
    objc.objc_getClass.restype = objc.sel_registerName.restype = ctypes.c_void_p
    objc.objc_getClass.argtypes = objc.sel_registerName.argtypes = [ctypes.c_char_p]

    def llamar(objeto, metodo, *args, tipo=ctypes.c_void_p):
        f = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, *[tipo] * len(args))(('objc_msgSend', objc))
        return f(objeto, objc.sel_registerName(metodo), *args)

    def texto(t):
        return llamar(objc.objc_getClass(b'NSString'), b'stringWithUTF8String:', t.encode(), tipo=ctypes.c_char_p)
    datos = llamar(llamar(objc.objc_getClass(b'NSBundle'), b'mainBundle'), b'infoDictionary')
    if datos:
        llamar(datos, b'setObject:forKey:', texto(NOMBRE), texto('CFBundleName'))


def main():
    if ES_MAC:
        try:
            poner_nombre_en_el_menu()
        except (OSError, AttributeError, TypeError):
            pass
    raiz = tk.Tk(className=NOMBRE)
    Ventana(raiz)
    raiz.mainloop()


if __name__ == '__main__':
    sys.exit(main())
