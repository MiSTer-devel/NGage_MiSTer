; SPDX-License-Identifier: GPL-2.0-or-later
.method public static getWidth(Ljavax/microedition/lcdui/Displayable;)I
    .limit stack 1
    .limit locals 1
    aload_0
    checkcast javax/microedition/lcdui/Canvas
    invokevirtual javax/microedition/lcdui/Canvas/getWidth()I
    ireturn
.end method
.method public static getHeight(Ljavax/microedition/lcdui/Displayable;)I
    .limit stack 1
    .limit locals 1
    aload_0
    checkcast javax/microedition/lcdui/Canvas
    invokevirtual javax/microedition/lcdui/Canvas/getHeight()I
    ireturn
.end method
.method public static platformRequest(Ljavax/microedition/midlet/MIDlet;Ljava/lang/String;)Z
    .limit stack 1
    .limit locals 2
    iconst_0
    ireturn
.end method
.method public static numAlphaLevels(Ljavax/microedition/lcdui/Display;)I
    .limit stack 1
    .limit locals 1
    iconst_2
    ireturn
.end method
