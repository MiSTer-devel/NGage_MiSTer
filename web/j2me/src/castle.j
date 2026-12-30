; SPDX-License-Identifier: GPL-2.0-or-later
; Castlevania's untransformed background tiles spill outside the clip
; with DirectGraphics. Use the ordinary clipped MIDP draw for TOP|LEFT
; and HCENTER|VCENTER. Keep the general path for every other case.
    iload 6
    ifne general
    iload 9
    bipush 20
    if_icmpeq plain
    iload 9
    iconst_3
    if_icmpne general
    iload 7
    iload 4
    iconst_1
    ishr
    isub
    istore 7
    iload 8
    iload 5
    iconst_1
    ishr
    isub
    istore 8
plain:
    .stack
        locals Object javax/microedition/lcdui/Graphics
        locals Object javax/microedition/lcdui/Image
        locals Integer
        locals Integer
        locals Integer
        locals Integer
        locals Integer
        locals Integer
        locals Integer
        locals Integer
    .end stack
    .stack use locals
        offset general
    .end stack
