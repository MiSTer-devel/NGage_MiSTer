; SPDX-License-Identifier: GPL-2.0-or-later
.field private static transform [I
.method static <clinit>()V
    .limit stack 4
    .limit locals 0
    bipush 8
    newarray int
    dup
    bipush 0
    sipush 0
    iastore
    dup
    bipush 1
    sipush 16384
    iastore
    dup
    bipush 2
    sipush 8192
    iastore
    dup
    bipush 3
    sipush 180
    iastore
    dup
    bipush 4
    sipush 8282
    iastore
    dup
    bipush 5
    sipush 270
    iastore
    dup
    bipush 6
    sipush 90
    iastore
    dup
    bipush 7
    sipush 8462
    iastore
    putstatic DSH/transform [I
    return
.end method
.method private static either(III)I
    .limit stack 3
    .limit locals 3
    iload_0
    iload_1
    iload_0
    isub
    iload_2
    imul
    iadd
    ireturn
.end method


; The QD reads TYPE_INT_888 pixels with the wrong byte order. Use 8888.
.method public static drawRGB(Ljavax/microedition/lcdui/Graphics;[IIIIIIIZ)V
    .limit stack 12
    .limit locals 9
    aload_0
    invokestatic com/nokia/mid/ui/DirectUtils/getDirectGraphics(Ljavax/microedition/lcdui/Graphics;)Lcom/nokia/mid/ui/DirectGraphics;
    aload_1
    iload 8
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
