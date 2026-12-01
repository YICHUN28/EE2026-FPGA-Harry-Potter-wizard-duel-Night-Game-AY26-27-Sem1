"""Constants of the UI v3 start menu for rtl/vga_display.v, computed from the font widths
(font16_w.mem) exactly as vga_reference.menu_ops() / footer_layout() do. Prints the Verilog of the
menu painter ops and the key caps; paste into vga_display.v after changing a menu string.

  python ui_v3_tables.py --mem ../mem
"""
import argparse

import text_rom
import vga_reference as vr

STR_ID = {t: i for i, t in enumerate(text_rom.STR)}
NAME_ID = (34, 36, 58)


def menu_ops_verilog(art):
    out, op = [], 0
    for k in range(3):
        x0, cx, sl = vr.CARD_X0[k], vr.CARD_X0[k] + vr.CARD_W // 2, 20 * k
        sel = f"(f_sel==2'd{k})"
        r0 = f"({sel}?5'd6:5'd7)"
        def px_c(t):
            return cx - (vr.text_width(art, t) >> 1)
        rows = [("K_NUM", 1, f"{sel}?T_GOLD:T_LABEL", k + 1, x0 + 24 - (vr.text_width(art, str(k + 1)) >> 1), ""),
                ("K_STR", 7, "T_WHITE", NAME_ID[k], px_c(vr.CARD_NAME[k]), "")]
        rows += [("K_STR", 9 + j, "T_LABEL", STR_ID[t], px_c(t), "") for j, t in enumerate(vr.CARD_LINES[k])]
        rows.append(("K_STR", 13, "T_GOLD", STR_ID["CLICK TO BEGIN"], px_c("CLICK TO BEGIN"), sel))
        for kind, dr, clr, arg, px, cond in rows:
            body = (f"o_kind={kind};o_row={r0}+5'd{dr};o_col={sl};o_clr={clr};o_arg={arg};"
                    f"o_pxv=1;o_px=10'd{px};")
            out.append(f"                7'd{op}:" + (f"if({cond})" if cond else "") + f"begin {body} end")
            op += 1
    sl = 0
    for (key, act), (_, _, kx, ax) in zip(vr.FOOTER, vr.footer_layout(art)):
        for t, x, clr, s in ((key, kx, "T_GOLD", sl), (act, ax, "T_WHITE", sl + len(key))):
            out.append(f"                7'd{op}:begin o_kind=K_STR;o_row=5'd{vr.FOOT_ROW};o_col={s};o_clr={clr};"
                       f"o_arg={STR_ID[t]};o_pxv=1;o_px=10'd{x}; end")
            op += 1
        sl += len(key) + len(act)
    return "\n".join(out)


def keycaps_verilog(art):
    caps = vr.footer_layout(art)
    conds = " || ".join(f"(x>=10'd{x0}&&x<10'd{x0 + w})" for x0, w, _, _ in caps)
    left = "\n".join(f"        else if(x<10'd{x0 + w})begin k_x0=10'd{x0};k_w=6'd{w};end" for x0, w, _, _ in caps)
    return f"    // key caps: {caps}\n    wire key_in={conds};\n{left}"


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--mem", default="../mem")
    a = ap.parse_args()
    art = vr.Art(a.mem)
    print(menu_ops_verilog(art))
    print(keycaps_verilog(art))
    print("round px", 628 - vr.text_width(art, "Round 00/20"))
