; SPDX-License-Identifier: GPL-2.0-or-later
; Copy one brush through a bounded surface. Preserve the terrain under
; transparent pixels before drawing the brush, including flipped brushes.
.class public final LTile
.super java/lang/Object

.method public static a(Ld;Lg;Lg;IIIIIII)V
    .limit stack 10
    .limit locals 12
    iload 5
    iload 6
    invokestatic javax/microedition/lcdui/Image/createImage(II)Ljavax/microedition/lcdui/Image;
    astore 10
    aload 10
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    astore 11
    aload 11
    aload_2
    getfield g/a Ljavax/microedition/lcdui/Image;
    iload 7
    ineg
    iload 8
    ineg
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    iload 9
    invokestatic java/lang/Math/abs(I)I
    iconst_1
    invokestatic java/lang/Math/min(II)I
    istore 9
    aload 11
    invokestatic com/nokia/mid/ui/DirectUtils/getDirectGraphics(Ljavax/microedition/lcdui/Graphics;)Lcom/nokia/mid/ui/DirectGraphics;
    aload_1
    getfield g/a Ljavax/microedition/lcdui/Image;
    iload_3
    ineg
    iload 4
    ineg
    iload 4
    iconst_2
    imul
    iload 6
    iadd
    aload_1
    getfield g/b I
    isub
    iload 9
    imul
    iadd
    bipush 20
    iload 9
    sipush 16384
    imul
    invokeinterface com/nokia/mid/ui/DirectGraphics/drawImage(Ljavax/microedition/lcdui/Image;IIII)V 6
    aload_2
    getfield g/a Ljavax/microedition/lcdui/Image;
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    aload 10
    iload 7
    iload 8
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    return
.end method
