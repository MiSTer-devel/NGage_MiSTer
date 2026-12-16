; SPDX-License-Identifier: GPL-2.0-or-later
.method public static drawRegion(Ljavax/microedition/lcdui/Graphics;Ljavax/microedition/lcdui/Image;IIIIIIII)V
    .limit stack 9
    .limit locals 19
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipX()I
    istore 10
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipY()I
    istore 11
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipWidth()I
    istore 12
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipHeight()I
    istore 13
    iload 6
    iconst_2
    ishr
    istore 14
    iload 2
    aload_1
    invokevirtual javax/microedition/lcdui/Image/getWidth()I
    iload 4
    isub
    iload 2
    isub
    iload 6
    iconst_1
    ishr
    iconst_1
    iand
    invokestatic DSH/either(III)I
    istore 15
    iload 4
    iload 5
    iload 14
    invokestatic DSH/either(III)I
    istore 17
    iload 7
    iload 17
    iconst_1
    ishr
    iload 9
    iconst_0
    ishr
    iconst_1
    iand
    imul
    isub
    iload 17
    iload 9
    iconst_3
    ishr
    iconst_1
    iand
    imul
    isub
    istore 7
    iload 3
    aload_1
    invokevirtual javax/microedition/lcdui/Image/getHeight()I
    iload 5
    isub
    iload 3
    isub
    iload 6
    iconst_0
    ishr
    iconst_1
    iand
    invokestatic DSH/either(III)I
    istore 16
    iload 5
    iload 4
    iload 14
    invokestatic DSH/either(III)I
    istore 18
    iload 8
    iload 18
    iconst_1
    ishr
    iload 9
    iconst_1
    ishr
    iconst_1
    iand
    imul
    isub
    iload 18
    iload 9
    iconst_5
    ishr
    iconst_1
    iand
    imul
    isub
    istore 8
    aload_0
    iload 7
    iload 8
    iload 17
    iload 18
    invokevirtual javax/microedition/lcdui/Graphics/clipRect(IIII)V
    aload_0
    invokestatic com/nokia/mid/ui/DirectUtils/getDirectGraphics(Ljavax/microedition/lcdui/Graphics;)Lcom/nokia/mid/ui/DirectGraphics;
    aload_1
    iload 7
    iload 15
    iload 16
    iload 14
    invokestatic DSH/either(III)I
    isub
    iload 8
    iload 16
    iload 15
    iload 14
    invokestatic DSH/either(III)I
    isub
    bipush 20
    getstatic DSH/transform [I
    iload 6
    iaload
    invokeinterface com/nokia/mid/ui/DirectGraphics/drawImage(Ljavax/microedition/lcdui/Image;IIII)V 6
    aload_0
    iload 10
    iload 11
    iload 12
    iload 13
    invokevirtual javax/microedition/lcdui/Graphics/setClip(IIII)V
    return
.end method
