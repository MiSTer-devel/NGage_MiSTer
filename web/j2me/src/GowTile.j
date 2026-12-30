; SPDX-License-Identifier: GPL-2.0-or-later
; Native DirectGraphics flips can leak the whole atlas outside the clip
; of a mutable bitmap. Limit the target itself to the sprite dimensions.
.bytecode 47.0
.class public final GowTile
.super java/lang/Object

.method public static a(Lc;Lb;III)V
    .limit stack 5
    .limit locals 11
    ; The game's unflipped path uses ordinary MIDP clipping. Draw straight
    ; to the terrain without allocating a scratch image for every tile.
    iload 4
    ifne flipped
    aload_0
    aload_1
    getfield b/g Ljavax/microedition/lcdui/Graphics;
    iload_2
    iload_3
    iconst_0
    invokevirtual c/a(Ljavax/microedition/lcdui/Graphics;III)V
    return
flipped:
    .stack
        locals Object c
        locals Object b
        locals Integer
        locals Integer
        locals Integer
    .end stack
    aload_0
    iload 4
    invokevirtual c/a(I)I
    istore 5
    aload_0
    iload 4
    invokevirtual c/b(I)I
    istore 6
    iload_2
    iload 5
    iadd
    istore 7
    iload_3
    iload 6
    iadd
    istore 8
    aload_0
    getfield c/c S
    aload_0
    getfield c/d S
    invokestatic javax/microedition/lcdui/Image/createImage(II)Ljavax/microedition/lcdui/Image;
    astore 9
    aload 9
    invokevirtual javax/microedition/lcdui/Image/getGraphics()Ljavax/microedition/lcdui/Graphics;
    astore 10
    ; Composite onto a copy of the underlying terrain to preserve transparency.
    aload 10
    aload_1
    getfield b/f Ljavax/microedition/lcdui/Image;
    iload 7
    ineg
    iload 8
    ineg
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    aload_0
    aload 10
    iload 5
    ineg
    iload 6
    ineg
    iload 4
    invokevirtual c/a(Ljavax/microedition/lcdui/Graphics;III)V
    aload_1
    getfield b/g Ljavax/microedition/lcdui/Graphics;
    aload 9
    iload 7
    iload 8
    bipush 20
    invokevirtual javax/microedition/lcdui/Graphics/drawImage(Ljavax/microedition/lcdui/Image;III)V
    return
.end method
