#!/usr/bin/env python3
"""Write healthr/bls.tsv from the data spreadsheet of the BLS 4.0 download.

Usage: make_food_table.py BLS_4_0_Daten_2025_DE.xlsx
"""
import re
import sys
import zipfile
from pathlib import Path
from xml.etree import ElementTree

CODE, NAME = "BLS Code", "Food name"
# Component codes in the order of the columns the app reads: kcal, protein, carbs, fat, sugar, fiber.
NUTRIENTS = ["ENERCC", "PROT625", "CHO", "FAT", "SUGAR", "FIBT"]


def rows(path):
    book = zipfile.ZipFile(path)
    shared = [
        "".join(t.text or "" for t in item.findall(".//{*}t"))
        for item in ElementTree.fromstring(book.read("xl/sharedStrings.xml")).findall("{*}si")
    ]
    for _, row in ElementTree.iterparse(book.open("xl/worksheets/sheet1.xml")):
        if not row.tag.endswith("}row"):
            continue
        cells = {}
        for cell in row.findall("{*}c"):
            column = re.match("[A-Z]+", cell.get("r")).group()
            if cell.get("t") == "inlineStr":
                cells[column] = "".join(t.text or "" for t in cell.findall(".//{*}t"))
            elif (value := cell.find("{*}v")) is not None:
                cells[column] = shared[int(value.text)] if cell.get("t") == "s" else value.text
        row.clear()
        yield cells


def amount(text):
    # "TR" and the below-detection marks are measured traces; "-" means no data.
    if text == "TR" or text.startswith("<LO"):
        return "0"
    if text in ("", "-"):
        return ""
    return f"{round(float(text), 3):g}"


def main():
    table = rows(sys.argv[1])
    header = next(table)
    columns = {title: column for column, title in header.items()}
    wanted = [columns[CODE], columns[NAME]]
    for code in NUTRIENTS:
        wanted.append(next(c for c, title in header.items()
                           if title.startswith(code + " ") and title.endswith("/100g]")))
    lines = []
    for row in table:
        values = [row.get(column, "") for column in wanted]
        lines.append("\t".join(values[:2] + [amount(v) for v in values[2:]]))
    out = Path(__file__).resolve().parent.parent / "healthr" / "bls.tsv"
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"{len(lines)} foods")


if __name__ == "__main__":
    main()
