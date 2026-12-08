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
# Talon's claw marks as 28 x 28 colours on the header's colour (made from docs/logo.svg), drawn with table cells:
# a picture would be blocked by Outlook until the reader allows pictures.
LOGO = """
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 200040 202060 404060 404080 202060 200040 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 000040 200040 200040 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 202060 8080a0 c0c0e0 c0e0ff c0c0ff c0c0e0 6060a0 1e1b4b 1e1b4b 1e1b4b 202040 202060 6060a0 8080a0 6080a0 404060 202040 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b a0c0e0 e0ffff c0e0ff c0e0ff c0c0ff c0c0ff c0e0ff 8080c0 1e1b4b 1e1b4b 606080 c0e0ff e0e0ff e0e0ff c0e0ff c0c0ff 6060a0 202040 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 404060 e0e0ff c0e0ff c0e0ff c0c0ff c0c0ff c0c0ff c0c0ff c0c0ff 606080 000040 c0c0e0 e0e0ff c0c0ff c0c0ff c0c0ff c0c0ff c0c0ff 404080 202040 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 404060 c0e0ff c0e0ff c0c0ff c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff a0a0ff 1e1b4b a0a0e0 e0e0ff c0c0ff c0c0ff c0c0ff c0c0ff c0c0ff a0a0e0 1e1b4b 1e1b4b
1e1b4b 200040 1e1b4b 404060 202060 1e1b4b 1e1b4b 1e1b4b a0a0c0 e0e0ff c0c0ff c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff c0c0ff 6060a0 606080 e0e0ff c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff c0c0ff 6060a0 200040
1e1b4b 8080a0 c0c0e0 c0c0ff c0c0ff 80a0c0 402060 202040 202060 a0c0e0 c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff a0c0ff a0c0ff a0a0ff 1e1b4b 8080c0 c0e0ff c0c0ff c0c0ff a0c0ff a0c0ff a0c0ff a0a0e0 1e1b4b
8080c0 e0ffff c0e0ff c0e0ff c0c0ff c0e0ff a0a0e0 202060 200040 404080 c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff a0c0ff a0a0ff c0c0ff 404080 1e1b4b a0c0e0 c0c0ff a0c0ff a0c0ff a0c0ff a0a0ff a0a0ff 404080
c0c0e0 e0e0ff c0c0ff c0c0ff c0c0ff c0c0ff c0c0ff 8080c0 1e1b4b 200040 6060a0 c0c0ff a0c0ff a0c0ff a0c0ff a0a0ff a0a0ff c0c0ff 8080c0 000040 404080 c0c0ff a0c0ff a0c0ff a0a0ff a0a0ff c0a0ff 6060a0
8080c0 e0e0ff c0c0ff c0c0ff c0c0ff c0c0ff a0c0ff a0c0ff 404080 202040 1e1b4b a0a0e0 a0c0ff a0c0ff a0c0ff a0a0ff a0a0ff c0a0ff a080e0 1e1b4b 202040 8080c0 a0c0ff a0a0ff a0a0ff a0a0ff c0a0ff 8080c0
202060 a0c0e0 c0e0ff c0c0ff c0c0ff a0c0ff a0c0ff a0c0ff 8080e0 1e1b4b 202040 606080 a0c0ff a0a0ff a0a0ff a0a0ff a0a0ff c0a0ff a0a0ff 402060 200040 404080 a0c0ff a0a0ff a0a0ff a0a0ff c0a0ff a080e0
200040 404060 c0c0ff c0c0ff a0c0ff a0c0ff a0c0ff a0a0ff a0a0ff 404060 1e1b4b 1e1b4b a0a0e0 a0c0ff a0a0ff a0a0ff a0a0ff a0a0ff c0a0ff 404080 1e1b4b 1e1b4b 8080e0 c0c0ff a0a0ff a0a0ff c0a0ff a080e0
1e1b4b 200040 6060a0 c0c0ff a0c0ff a0c0ff a0a0ff a0a0ff c0c0ff 6060a0 202040 202040 6060a0 c0c0ff a0a0ff a0a0ff a0a0ff c0a0ff c0a0ff 404080 1e1b4b 202040 6060a0 c0c0ff a0a0ff c0a0ff c0a0ff a080e0
1e1b4b 1e1b4b 1e1b4b a0a0e0 a0c0ff a0a0ff a0a0ff a0a0ff c0a0ff 8080c0 1e1b4b 1e1b4b 404060 a0a0ff a0a0ff a0a0ff c0a0ff c0a0ff c0a0ff 404080 1e1b4b 1e1b4b 404060 a0a0ff c0a0ff c0a0ff c0a0ff a080e0
1e1b4b 1e1b4b 202040 406080 a0c0ff a0a0ff a0a0ff a0a0ff c0a0ff a080e0 1e1b4b 1e1b4b 1e1b4b 8080e0 c0a0ff a0a0ff c0a0ff c0a0ff c0a0ff 404080 1e1b4b 1e1b4b 1e1b4b a080e0 c0a0ff c0a0ff c0a0ff 8080c0
1e1b4b 1e1b4b 1e1b4b 1e1b4b a0a0e0 a0c0ff a0a0ff a0a0ff c0a0ff a080e0 1e1b4b 1e1b4b 202040 6060a0 c0a0ff a0a0ff c0a0ff c0a0ff c0a0ff 402060 1e1b4b 1e1b4b 202040 8080c0 c0a0ff c0a0ff c0a0ff 6060a0
1e1b4b 1e1b4b 1e1b4b 200040 6060a0 c0c0ff a0a0ff a0a0ff c0a0ff a080e0 202060 1e1b4b 202040 404080 c0a0ff c0a0ff c0a0ff c0a0ff a080e0 202060 1e1b4b 1e1b4b 202040 8060c0 c0a0ff c0a0ff c0a0ff 404080
1e1b4b 1e1b4b 1e1b4b 1e1b4b 404060 c0a0ff a0a0ff c0a0ff c0a0ff a080e0 1e1b4b 1e1b4b 1e1b4b 402060 c0a0ff c0a0ff c0a0ff c0a0ff a080e0 1e1b4b 1e1b4b 1e1b4b 202040 6060a0 c0a0ff c0a0ff a080e0 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b a0a0e0 c0a0ff c0a0ff c0a0ff a080e0 1e1b4b 1e1b4b 1e1b4b 202060 a0a0e0 c0a0ff c0a0ff c0a0ff 6060a0 202040 1e1b4b 1e1b4b 202040 6060a0 c0a0ff c0a0ff 604080 202040
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 8080c0 c0a0ff c0a0ff c0a0ff 8060c0 202040 1e1b4b 1e1b4b 1e1b4b a080e0 c0a0ff c0a0ff c080ff 402060 1e1b4b 1e1b4b 1e1b4b 202040 6060a0 c0a0ff a080e0 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 6060a0 c0a0ff c0a0ff c0a0ff 6040a0 202040 1e1b4b 1e1b4b 1e1b4b a080e0 c0a0ff c0a0ff 8060c0 202040 1e1b4b 1e1b4b 1e1b4b 202040 8060c0 c0a0ff 402060 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 6060a0 c0a0ff c0a0ff c080ff 402060 1e1b4b 1e1b4b 1e1b4b 1e1b4b a080e0 c0a0ff c080ff 404060 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b a080e0 6040a0 202040 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 604080 c0a0ff c0a0ff 8060c0 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b a080e0 c0a0ff 8060a0 202040 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 404080 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 604080 c0a0ff c080ff 404080 1e1b4b 1e1b4b 1e1b4b 1e1b4b 202060 c0a0ff a080e0 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 202040 6040a0 e0a0ff 8060c0 202040 1e1b4b 1e1b4b 1e1b4b 202040 404080 c080ff 402060 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 002040 8060c0 a080e0 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 404080 404080 202040 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 8060c0 402060 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b 1e1b4b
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
            cells.append(f'<td{" colspan=" + chr(34) + str(n) + chr(34) if n > 1 else ""} width="{n}" height="1" bgcolor="#{row[i]}" '
                         f'style="height:1px;font-size:1px;line-height:1px;mso-line-height-rule:exactly"></td>')
            i = j + 1
        out.append("<tr>" + "".join(cells) + "</tr>")
    return ('<table role="presentation" cellpadding="0" cellspacing="0" width="28" style="border-collapse:collapse;width:28px">'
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
             f'<td width="28" style="width:28px">{_logo()}</td>'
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
