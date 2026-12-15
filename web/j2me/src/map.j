; SPDX-License-Identifier: GPL-2.0-or-later
; Metal Slug Mobile 3. Keep a single 16x16 scratch image for the scrolling map.
.method public static createImage(II)Ljavax/microedition/lcdui/Image;
    .limit stack 2
    .limit locals 2
    bipush 16
    bipush 16
    invokestatic javax/microedition/lcdui/Image/createImage(II)Ljavax/microedition/lcdui/Image;
    dup
    putstatic DSH/tile Ljavax/microedition/lcdui/Image;
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    putstatic DSH/pen Ljavax/microedition/lcdui/Graphics;
    iload_0
    iload_1
    invokestatic javax/microedition/lcdui/Image/createImage(II)Ljavax/microedition/lcdui/Image;
    dup
    putstatic DSH/layer Ljavax/microedition/lcdui/Image;
    areturn
.end method
; Composite the existing background and transparent tile within the scratch
; bounds, then draw only this tile into the map. No on-screen calls use this.
.method public static drawImage(Ljavax/microedition/lcdui/Graphics;Ljavax/microedition/lcdui/Image;III)V
    .limit stack 5
    .limit locals 7
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipX()I
    istore 5
    aload_0
    invokevirtual javax/microedition/lcdui/Graphics/getClipY()I
    istore 6
    getstatic DSH/pen Ljavax/microedition/lcdui/Graphics;
    getstatic DSH/layer Ljavax/microedition/lcdui/Image;
    iload 5
    ineg
    iload 6
    ineg
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    getstatic DSH/pen Ljavax/microedition/lcdui/Graphics;
    aload_1
    iload_2
    iload 5
    isub
    iload_3
    iload 6
    isub
    iload 4
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    aload_0
    getstatic DSH/tile Ljavax/microedition/lcdui/Image;
    iload 5
    iload 6
    iload 4
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    return
.end method
