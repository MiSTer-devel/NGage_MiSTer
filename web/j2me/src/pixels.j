; SPDX-License-Identifier: GPL-2.0-or-later
; Read back the source rectangle through a transparent Nokia bitmap.
.method public static getRGB(Ljavax/microedition/lcdui/Image;[IIIIIII)V
    .limit stack 10
    .limit locals 10
    iload 6
    iload 7
    iconst_0
    invokestatic com/nokia/mid/ui/DirectUtils/createImage(III)Ljavax/microedition/lcdui/Image;
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    astore 8
    aload 8
    aload_0
    iload 4
    ineg
    iload 5
    ineg
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    aload 8
    invokestatic com/nokia/mid/ui/DirectUtils/getDirectGraphics(Ljavax/microedition/lcdui/Graphics;)Lcom/nokia/mid/ui/DirectGraphics;
    aload_1
    iload_2
    iload_3
    iconst_0
    iconst_0
    iload 6
    iload 7
    sipush 8888
    invokeinterface com/nokia/mid/ui/DirectGraphics/getPixels([IIIIIIII)V 9
    return
.end method
