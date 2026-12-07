"""How Talon's emails look: a plain-text part and an HTML part made of tables and solid
colours only, without a single image, so they look the same in every mail app, also in
Outlook with pictures blocked (its default) and in classic Outlook's limited HTML."""
from __future__ import annotations

import html
import re
from dataclasses import dataclass, field
from typing import List, Optional, Tuple

# status -> (label background, label text, button)
STATUS = {
    "ok": ("#dcfce7", "#166534", "#4f46e5"),
    "bad": ("#fee2e2", "#991b1b", "#dc2626"),
    "warn": ("#fef3c7", "#92400e", "#4f46e5"),
    "info": ("#e0e7ff", "#3730a3", "#4f46e5"),
}
NOTE = {"ok": ("#f0fdf4", "#166534"), "bad": ("#fef2f2", "#991b1b"),
        "warn": ("#fffbeb", "#92400e"), "info": ("#eef2ff", "#3730a3")}
# Talon's logo as 17 x 17 colours (made from web/favicon.svg), drawn with table cells:
# a picture would be blocked by Outlook until the reader allows pictures.
LOGO = """
1e1b4b 201d4e 32326f 3f3e84 42418b 44438d 43418b 43418b 403c86 3f3a84 3c367f 3b357d 372e76 332a70 2b2261 1f1b4c 1e1b4b
252357 3b3b7e 43438b 45448f 474692 474692 464591 44428e 433f8a 403b86 3e3882 3c357e 3a317b 372d76 362a72 302569 221c51
2d2d68 414188 43438c 474793 494896 4a4a98 484694 474491 433f8c 423d89 3e3884 3d3680 3a317b 392e79 352973 342770 281d5b
39397b 414089 45448f 474793 4b4b99 9094cc bcc5f3 a4ace6 605fa9 58549a a7abdb a2a8de 57539b 382d78 372a75 342670 2e2168
3c3b81 424089 44428d 484794 4e4c9a cdd7fe c1ccfd b6c3fd a2aef3 7979b7 c8d2fe bbc7fe a4b1f3 443a86 362974 352672 30206b
3e3c83 4f4e93 a6acdc a1a8e0 5959a4 9095d0 bac6fd aebcfc a6b2fc 7875c3 b0b9ef b1bffd a6b3fc 716bba 372975 342571 32216d
3c3980 8789bf c6d1fd b9c6fd 9eaaee 4f4b98 9fa9e9 a7b6fc a8adfc 9a92e7 59549e a9b7fd a9adfc 978ce2 352774 352471 311f6c
3c387e 4e4c91 b8c3f8 b0bdfc a6b2fc 6a66b5 6161ab a7b0fc aca8fc af9ffb 3f3482 888bd8 aca7fc ae9af8 352673 34226f 311e6d
39347a 3c377f 6667ab a7b6fd a9acfc 8c82d7 413986 a0a0f0 aea3fc b39bfc 433685 5e55a4 afa0fc b194f8 352371 34226f 301c6a
383278 39337b 3c357e 979ce8 ada6fc a18dea 3e3682 7d75c7 b19efc b696fc 3f317f 473988 b39bfc a17ee3 352271 321f6d 301b6a
362e74 383179 39307a 6b66b4 b0a0fc a388e9 3b317e 6c5fb2 b498fc a884eb 372a78 382977 b695fc 7959b8 321f6e 321d6c 2e1867
352c71 352d74 372e76 544a97 b49afc 9374d6 3a2e7a 584a9b b794fc 7c5cbb 372876 3c2b7a b087f2 412a7c 321d6c 301969 2e1767
31276c 342a71 352a72 453884 b793fc 6b50aa 372a75 5e4a9f b48af6 432f80 352471 453182 4f358c 331e6c 2f1a69 301868 2c1364
2e2366 31266c 33276e 4a3a88 a57ee6 3b2b77 362773 6b52ab 6548a3 34226f 342170 331f6d 311d6c 2f1a69 2f1868 2e1565 29135e
271e5b 30236a 30226a 4e3c8a 453180 33246f 31226e 392673 31206d 33206e 301d6b 321c6b 2f1967 301767 2c1364 2d1362 261459
1f1b4c 2b1e61 2f1f67 2f2067 302069 301f6a 301f6a 311d69 301d6b 301c69 2f1a68 2f1866 2e1666 2d1463 2c1162 2b125f 1f1a4c
1e1b4b 1e1a4c 261b59 2c1c62 2b1b63 2f1c66 2e1a65 301b67 2d1866 2e1966 2d1664 2e1564 2a1160 2a135f 261459 1f1a4d 1e1b4b
"""


def _logo() -> str:
    out = []
    rows = [r.split() for r in LOGO.strip().splitlines()]
    for row in rows:
        cells, i = [], 0
        while i < len(row):            # cells of the same colour side by side: one wider cell
            j = i
            while j + 1 < len(row) and row[j + 1] == row[i]:
                j += 1
            n = j - i + 1
            cells.append(f'<td{" colspan=" + chr(34) + str(n) + chr(34) if n > 1 else ""} width="{2 * n}" height="2" bgcolor="#{row[i]}" '
                         f'style="height:2px;font-size:1px;line-height:1px;mso-line-height-rule:exactly"></td>')
            i = j + 1
        out.append("<tr>" + "".join(cells) + "</tr>")
    return ('<table role="presentation" cellpadding="0" cellspacing="0" width="34" style="border-collapse:collapse;width:34px">'
            + "".join(out) + "</table>")


FONT = "'Segoe UI',-apple-system,Helvetica,Arial,sans-serif"


@dataclass
class Mail:
    """One email's content. Text may hold **bold** parts."""
    title: str
    lead: str = ""
    status: str = "info"                 # ok, bad, warn, info
    label: str = ""                      # the small coloured label above the title
    tiles: List[Tuple[str, str, str]] = field(default_factory=list)   # (name, value, small line)
    chips: List[Tuple[str, bool]] = field(default_factory=list)       # (text, is a problem)
    note: str = ""                       # "What to do" and the like
    note_status: str = ""
    rows: List[Tuple[str, str]] = field(default_factory=list)         # (name, value)
    page: Optional[str] = None           # the page of Talon the button opens ("/backup")
    button: str = ""                     # the button's text


def _md(text: str) -> str:
    """Escapes and turns **bold** into <b>; line breaks stay."""
    out = html.escape(text)
    out = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", out)
    return out.replace("\n", "<br>")


def _plain(text: str) -> str:
    return re.sub(r"\*\*(.+?)\*\*", r"\1", text)


def from_text(subject: str, body: str) -> Mail:
    """An email given as plain text only: the first paragraph leads, the rest is a note."""
    parts = [p.strip() for p in re.split(r"\n\s*\n", body.strip()) if p.strip()]
    lead = parts[0] if parts else ""
    if lead.splitlines() and lead.splitlines()[0].strip() == subject.strip():
        lead = "\n".join(lead.splitlines()[1:]).strip()      # the subject repeated as first line
    return Mail(title=subject, lead=lead, note="\n\n".join(parts[1:]))


def render(m: Mail, *, host: str, when: str, footer: str, links: List[Tuple[str, str]]) -> Tuple[str, str]:
    """(plain text, HTML). `links`: (label, base address) of Talon's web interface, the
    first one gets the button; none known: no button (an address is never guessed)."""
    page = m.page or "/"
    urls = [(lbl, base.rstrip("/") + page) for lbl, base in links]

    # ---- plain text
    t = [_plain(m.title), "=" * min(len(_plain(m.title)), 60), ""]
    if m.lead:
        t += [_plain(m.lead), ""]
    for name, value, small in m.tiles:
        t.append(f"{name}: {_plain(value)}" + (f" ({_plain(small)})" if small else ""))
    if m.chips:
        t.append("Disks: " + ", ".join(c for c, _bad in m.chips))
    for name, value in m.rows:
        t.append(f"{name}: {_plain(value)}")
    if m.tiles or m.chips or m.rows:
        t.append("")
    if m.note:
        t += [_plain(m.note), ""]
    for i, (lbl, url) in enumerate(urls):
        t.append(f"{m.button or 'Open Talon'}{'' if i == 0 else ' (' + lbl + ')'}: {url}")
    if urls:
        t.append("")
    t += ["-- ", _plain(footer)]
    text = "\n".join(t)

    # ---- HTML
    pill_bg, pill_fg, btn = STATUS.get(m.status, STATUS["info"])
    td = f"font-family:{FONT};"
    h: List[str] = []
    h.append(f'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
             f'<meta name="color-scheme" content="light only"><title>{html.escape(m.title)}</title></head>'
             f'<body style="margin:0;padding:0;background:#eeeef3">'
             f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#eeeef3"><tr><td align="center" style="padding:24px 12px">'
             f'<table role="presentation" width="600" cellpadding="0" cellspacing="0" bgcolor="#ffffff" style="width:600px;max-width:100%;background:#ffffff;border-radius:14px">')
    # header: the logo made of coloured cells, no picture
    h.append(f'<tr><td bgcolor="#1e1b4b" style="padding:16px 24px;background:#1e1b4b;border-radius:14px 14px 0 0">'
             f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>'
             f'<td width="34" style="width:34px">{_logo()}</td>'
             f'<td style="{td}padding-left:12px;color:#ffffff;font-size:16px;font-weight:bold">Talon</td>'
             f'<td align="right" style="{td}color:#c7d2fe;font-size:13px">{html.escape(host)} &middot; {html.escape(when)}</td>'
             f'</tr></table></td></tr>')
    # label, title, lead
    h.append(f'<tr><td style="{td}padding:26px 28px 6px">')
    if m.label:
        h.append(f'<table role="presentation" cellpadding="0" cellspacing="0"><tr><td bgcolor="{pill_bg}" '
                 f'style="{td}background:{pill_bg};color:{pill_fg};font-size:12px;font-weight:bold;padding:4px 10px;border-radius:999px;letter-spacing:.3px">'
                 f'{html.escape(m.label.upper())}</td></tr></table>')
    h.append(f'<div style="{td}font-size:22px;font-weight:bold;color:#111111;margin:12px 0 6px">{_md(m.title)}</div>')
    if m.lead:
        h.append(f'<div style="{td}color:#444444;font-size:15px;line-height:22px">{_md(m.lead)}</div>')
    h.append('</td></tr>')
    # tiles, two in a row
    if m.tiles:
        h.append('<tr><td style="padding:14px 28px 4px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">')
        for i in range(0, len(m.tiles), 2):
            pair = m.tiles[i:i + 2]
            h.append('<tr>')
            for j, (name, value, small) in enumerate(pair):
                if j:
                    h.append('<td width="4%" style="width:4%"></td>')
                h.append(f'<td width="48%" valign="top" bgcolor="#f4f4f8" style="{td}background:#f4f4f8;padding:12px 14px;border-radius:10px">'
                         f'<div style="font-size:12px;color:#777777">{_md(name)}</div>'
                         f'<div style="font-size:17px;font-weight:bold;color:#111111;margin-top:3px">{_md(value)}</div>'
                         + (f'<div style="font-size:12px;color:#777777;margin-top:2px">{_md(small)}</div>' if small else '')
                         + '</td>')
            if len(pair) == 1:
                h.append('<td width="4%"></td><td width="48%"></td>')
            h.append('</tr><tr><td height="10" style="height:10px;font-size:0;line-height:0">&nbsp;</td></tr>')
        h.append('</table></td></tr>')
    # chips (disks of an array)
    if m.chips:
        cells = "".join(
            f'<td bgcolor="{"#fee2e2" if bad else "#f4f4f8"}" style="{td}background:{"#fee2e2" if bad else "#f4f4f8"};'
            f'color:{"#991b1b" if bad else "#333333"};font-size:13px;{"font-weight:bold;" if bad else ""}padding:7px 10px;border-radius:8px">'
            f'{html.escape(c)}</td><td width="8" style="width:8px"></td>' for c, bad in m.chips)
        h.append(f'<tr><td style="padding:10px 28px 4px"><table role="presentation" cellpadding="0" cellspacing="0"><tr>{cells}</tr></table></td></tr>')
    # note
    if m.note:
        bg, fg = NOTE.get(m.note_status or m.status, NOTE["info"])
        h.append(f'<tr><td style="padding:10px 28px 4px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>'
                 f'<td bgcolor="{bg}" style="{td}background:{bg};color:{fg};font-size:14px;line-height:20px;padding:12px 14px;border-radius:10px">{_md(m.note)}</td>'
                 f'</tr></table></td></tr>')
    # rows
    if m.rows:
        h.append('<tr><td style="padding:8px 28px 4px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0">')
        for name, value in m.rows:
            h.append(f'<tr><td valign="top" style="{td}padding:9px 12px 9px 0;border-bottom:1px solid #eeeeee;font-size:14px;color:#777777">{_md(name)}</td>'
                     f'<td align="right" valign="top" style="{td}padding:9px 0;border-bottom:1px solid #eeeeee;font-size:14px;color:#333333">{_md(value)}</td></tr>')
        h.append('</table></td></tr>')
    # button (the first address), other addresses as a line below
    if urls:
        first = urls[0][1]
        h.append(f'<tr><td style="padding:18px 28px 6px"><table role="presentation" cellpadding="0" cellspacing="0"><tr>'
                 f'<td bgcolor="{btn}" style="background:{btn};border-radius:10px">'
                 f'<a href="{html.escape(first)}" style="{td}display:inline-block;padding:12px 20px;color:#ffffff;text-decoration:none;font-weight:bold;font-size:15px">'
                 f'{html.escape(m.button or "Open Talon")}</a></td></tr></table></td></tr>')
        if len(urls) > 1:
            more = " &middot; ".join(f'{html.escape(lbl)}: <a href="{html.escape(u)}" style="color:#4f46e5">{html.escape(u)}</a>' for lbl, u in urls[1:])
            h.append(f'<tr><td style="{td}padding:2px 28px 0;font-size:12px;color:#777777">{more}</td></tr>')
    h.append('<tr><td height="22" style="height:22px;font-size:0;line-height:0">&nbsp;</td></tr>')
    # footer
    h.append(f'<tr><td bgcolor="#fafafa" style="{td}background:#fafafa;border-top:1px solid #eeeeee;padding:16px 28px;font-size:12px;'
             f'color:#888888;line-height:18px;border-radius:0 0 14px 14px">{_md(footer)}</td></tr>')
    h.append('</table></td></tr></table></body></html>')
    return text, "".join(h)
