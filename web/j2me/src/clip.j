; SPDX-License-Identifier: GPL-2.0-or-later
; Untransformed, top-left regions. Doom RPG uses its own slow path for the rest.
.method public static drawRegion(Ljavax/microedition/lcdui/Graphics;Ljavax/microedition/lcdui/Image;IIIIIIII)V
    .limit stack 5
    .limit locals 14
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
    aload_0
    iload 7
    iload 8
    iload 4
    iload 5
    invokevirtual javax/microedition/lcdui/Graphics/clipRect(IIII)V
    aload_0
    aload_1
    iload 7
    iload_2
    isub
    iload 8
    iload_3
    isub
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    aload_0
    iload 10
    iload 11
    iload 12
    iload 13
    invokevirtual javax/microedition/lcdui/Graphics/setClip(IIII)V
    return
.end method
