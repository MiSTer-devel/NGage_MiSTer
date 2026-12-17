// SPDX-License-Identifier: GPL-2.0-or-later
// 22 by 16 setup display on the phone's 176-pixel-wide panel. Render
// here so the FPGA stores only the visible bitmap. The UART carries
// 32 bytes per scanline including 10 padding bytes.
#pragma once
#include <array>
#include <cstdint>
#include <string>
#include <string_view>

namespace setup {
using Row = std::array<uint8_t, 256>;
using Bitmap = std::array<Row, 16>;

// Five columns, low bit at the top.
inline std::array<uint8_t, 5> glyph(char c) {
    static constexpr uint8_t digits[][5] = {
        {62,81,73,69,62}, {0,66,127,64,0}, {66,97,81,73,70}, {33,65,69,75,49},
        {24,20,18,127,16}, {39,69,69,69,57}, {60,74,73,73,48}, {1,113,9,5,3},
        {54,73,73,73,54}, {6,73,73,41,30},
    };
    static constexpr uint8_t letters[][5] = {
        {126,9,9,9,126}, {127,73,73,73,54}, {62,65,65,65,34}, {127,65,65,34,28},
        {127,73,73,73,65}, {127,9,9,9,1}, {62,65,73,73,122}, {127,8,8,8,127},
        {0,65,127,65,0}, {32,64,65,63,1}, {127,8,20,34,65}, {127,64,64,64,64},
        {127,2,12,2,127}, {127,4,8,16,127}, {62,65,65,65,62}, {127,9,9,9,6},
        {62,65,81,33,94}, {127,9,25,41,70}, {38,73,73,73,50}, {1,1,127,1,1},
        {63,64,64,64,63}, {31,32,64,32,31}, {63,64,56,64,63}, {99,20,8,20,99},
        {3,4,120,4,3}, {97,81,73,69,67},
    };
    if (c >= 'a' && c <= 'z') c -= 'a' - 'A';
    if ((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z')) {
        const auto* p = c <= '9' ? digits[c - '0'] : letters[c - 'A'];
        return {p[0], p[1], p[2], p[3], p[4]};
    }
    switch (c) {
    case '.': return {0,96,96,0,0};
    case '-': return {8,8,8,8,8};
    case '_': return {64,64,64,64,64};
    case '/': return {32,16,8,4,2};
    case '<': return {8,20,34,65,0};
    case '>': return {0,65,34,20,8};
    case ':': return {0,54,54,0,0};
    default:  return {};
    }
}

struct Screen {
    Bitmap pixels{};

    void put(int x, int y, std::string_view text, bool inverse = false) {
        for (char c : text) {
            if (x >= 22) break;
            auto cols = glyph(c);
            for (int i = 0; i < 8; ++i) {
                uint8_t bits = 0;
                for (int j = 0; j < 5; ++j)
                    if ((cols[j] >> i) & 1) bits |= 0x40 >> j;
                pixels[y][32 * i + x] = inverse ? ~bits : bits;
            }
            ++x;
        }
    }

    void center(int y, std::string_view text) {
        put((22 - int(text.size())) / 2, y, text);
    }
};

enum Key { RIGHT = 0xd0, LEFT, DOWN, UP, SELECT, BACK, OK, ERASE, CANCEL, START };

// Raw PS/2 set 2 make codes from hps_io. Map the arrows and the
// keypad separately so numeric keypad digits can enter IPv4 addresses.
inline int decode(uint8_t code) {
    constexpr std::array<uint8_t, 38> keys{
        0x45,0x16,0x1e,0x26,0x25,0x2e,0x36,0x3d,0x3e,0x46,0x49,0x4e,
        0x1c,0x32,0x21,0x23,0x24,0x2b,0x34,0x33,0x43,0x3b,0x42,0x4b,0x3a,
        0x31,0x44,0x4d,0x15,0x2d,0x1b,0x2c,0x3c,0x2a,0x1d,0x22,0x35,0x1a,
    };
    constexpr uint8_t keypad[]{0x70,0x69,0x72,0x7a,0x6b,0x73,0x74,0x6c,0x75,0x7d};
    for (size_t i = 0; i < keys.size(); ++i)
        if (keys[i] == code) return "0123456789.-abcdefghijklmnopqrstuvwxyz"[i];
    for (int i = 0; i < 10; ++i)
        if (keypad[i] == code) return '0' + i;
    switch (code) {
    case 0x71: return '.';
    case 0x7b: return '-';
    case 0xf4: return RIGHT;
    case 0xeb: return LEFT;
    case 0xf2: return DOWN;
    case 0xf5: return UP;
    case 0x5a: case 0xda: return OK;
    case 0x66: case 0xf1: return ERASE;
    case 0x76: return CANCEL;
    default: return code >= RIGHT && code <= START ? code : 0;
    }
}

struct Editor {
    static constexpr std::string_view grid = "1234567890"
                                              "abcdefghij"
                                              "klmnopqrst"
                                              "uvwxyz.-<>";
    std::string address;
    int x = 0, y = 0;

    void draw(Screen& s) const {
        s.center(0, "JOIN");
        s.put(1, 2, "IP OR DOMAIN");
        std::string tail = address + "_";
        if (tail.size() > 40) tail.erase(0, tail.size() - 40);
        s.put(1, 3, tail.substr(0, 20));
        if (tail.size() > 20) s.put(1, 4, tail.substr(20));
        for (int i = 0; i < 40; ++i)
            s.put(1 + 2 * (i % 10), 6 + i / 10, grid.substr(i, 1), i == 10 * y + x);
        s.center(11, "A TYPE  B DELETE");
        s.center(14, "ENTER/START JOIN");
        s.center(15, "ESC/R CANCEL");
    }

    int edit(int key) {
        if (key == SELECT) {
            key = grid[10 * y + x];
            if (key == '<') key = ERASE;
            if (key == '>') key = OK;
        }
        switch (key) {
        case RIGHT: x = (x + 1) % 10; break;
        case LEFT:  x = (x + 9) % 10; break;
        case DOWN:  y = (y + 1) % 4; break;
        case UP:    y = (y + 3) % 4; break;
        case ERASE: case BACK:
            if (!address.empty()) address.pop_back();
            break;
        case OK: case START: return OK;
        case CANCEL: return CANCEL;
        default:
            // decode() and the grid already limit text to the address keys.
            if (address.size() < 253) address.push_back(char(key));
        }
        return 0;
    }
};
} // namespace setup
