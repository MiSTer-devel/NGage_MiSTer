; SPDX-License-Identifier: GPL-2.0-or-later
; MIDP 2.0's GameCanvas for a MIDP 1.0 phone with the Nokia UI API: a full-screen canvas with an
; off-screen image. getGraphics() draws into the image, flushGraphics() paints it and waits.
; No branches anywhere, so no CLDC StackMap attribute is needed.
.class public DGC
.super com/nokia/mid/ui/FullCanvas

.field private b Ljavax/microedition/lcdui/Image;

.method public <init>(Z)V
    .limit stack 3
    .limit locals 2
    aload_0
    invokespecial com/nokia/mid/ui/FullCanvas/<init>()V
    aload_0
    aload_0
    invokevirtual DGC/getWidth()I
    aload_0
    invokevirtual DGC/getHeight()I
    invokestatic javax/microedition/lcdui/Image/createImage(II)Ljavax/microedition/lcdui/Image;
    putfield DGC/b Ljavax/microedition/lcdui/Image;
    return
.end method

.method public getGraphics()Ljavax/microedition/lcdui/Graphics;
    .limit stack 1
    .limit locals 1
    aload_0
    getfield DGC/b Ljavax/microedition/lcdui/Image;
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    areturn
.end method

.method public flushGraphics()V
    .limit stack 1
    .limit locals 1
    aload_0
    invokevirtual DGC/repaint()V
    aload_0
    invokevirtual DGC/serviceRepaints()V
    return
.end method

.method protected paint(Ljavax/microedition/lcdui/Graphics;)V
    .limit stack 5
    .limit locals 2
    aload_1
    aload_0
    getfield DGC/b Ljavax/microedition/lcdui/Image;
    iconst_0
    iconst_0
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    return
.end method
