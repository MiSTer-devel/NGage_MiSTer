; SPDX-License-Identifier: GPL-2.0-or-later
; QD 4.10 swaps color channels in TYPE_INT_888_RGB. Use opaque ARGB.
.method public static drawRGB(Ljavax/microedition/lcdui/Graphics;[IIIIIIIZ)V
    .limit stack 12
    .limit locals 9
    aload_0
    invokestatic com/nokia/mid/ui/DirectUtils/getDirectGraphics(Ljavax/microedition/lcdui/Graphics;)Lcom/nokia/mid/ui/DirectGraphics;
    aload_1
    iconst_0
    iload_2
    iload_3
    iload 4
    iload 5
    iload 6
    iload 7
    iconst_0
    sipush 8888
    invokeinterface com/nokia/mid/ui/DirectGraphics/drawPixels([IZIIIIIIII)V 11
    return
.end method
