"""MkDocs hooks for the SWEEP OMOP ETL documentation site.

- Generates ``mapping_register.md`` at build time from
  ``docs/SWEEP_ETL_specification.xlsx``: one section per sheet, rendered as an
  HTML table per table in the sheet (a sheet holds the field mapping and smaller
  lookup tables), keeping the workbook's merged cells (rowspan/colspan).
- Rewrites links that leave ``docs/`` (e.g. ``../sql/omop/...``) to point at the
  file on GitHub, so they work on the website as well as in the repository view.

Nothing is written to disk: the register page exists only in the built site.
"""

from __future__ import annotations

import html
import re
from pathlib import Path

import openpyxl
from mkdocs.structure.files import File

WORKBOOK = "SWEEP_ETL_specification.xlsx"
REGISTER_PAGE = "mapping_register.md"
REPO_BLOB = "https://github.com/Uppsala-Monitoring-Centre/sweep-omop-etl/blob/main/"

_OUTSIDE_DOCS_LINK = re.compile(r"\]\(\.\./([^)\s]+)\)")


def _clean(value) -> str:
    if value is None:
        return ""
    text = str(value).replace("\xa0", " ").strip()
    # Let long source names such as [OBSERVATION_PERIOD]$observation_period_end_date wrap
    # after "$" and "]" instead of widening the column.
    return (
        html.escape(text)
        .replace("\n", "<br>")
        .replace("$", "$<wbr>")
        .replace("]", "]<wbr>")
    )


def _used_extent(ws) -> tuple[int, int]:
    """Last row and column holding a value (sheets often report trailing blanks)."""
    last_row = last_col = 0
    for row in ws.iter_rows():
        for cell in row:
            if cell.value is not None and str(cell.value).strip():
                last_row = max(last_row, cell.row)
                last_col = max(last_col, cell.column)
    return last_row, last_col


def _has_value(ws, r: int, c: int) -> bool:
    value = ws.cell(r, c).value
    return value is not None and bool(str(value).replace("\xa0", " ").strip())


def _sheet_tables(ws) -> list[str]:
    """Render a sheet as one or more tables.

    A sheet holds the field mapping table and, below it, smaller tables (concept
    mappings, eligibility criteria) separated by blank rows. Each starts with a
    title row (only the first cell filled) followed by its own header row. Every
    table is rendered separately, with only the columns it uses.
    """
    n_rows, n_cols = _used_extent(ws)
    if n_rows < 2:
        return ["_No mapping rows documented in this sheet._"]

    spans: dict[tuple[int, int], tuple[int, int]] = {}
    covered: set[tuple[int, int]] = set()
    for rng in ws.merged_cells.ranges:
        top, left = rng.min_row, rng.min_col
        bottom, right = min(rng.max_row, n_rows), min(rng.max_col, n_cols)
        if top > n_rows or left > n_cols:
            continue
        spans[(top, left)] = (bottom - top + 1, right - left + 1)
        covered.update(
            (r, c)
            for r in range(top, bottom + 1)
            for c in range(left, right + 1)
            if (r, c) != (top, left)
        )

    # Split into blocks at blank rows that no merged cell runs through.
    blocks: list[list[int]] = [[]]
    for r in range(1, n_rows + 1):
        blank = not any(_has_value(ws, r, c) for c in range(1, n_cols + 1))
        if blank and not any((r, c) in covered for c in range(1, n_cols + 1)):
            if blocks[-1]:
                blocks.append([])
        else:
            blocks[-1].append(r)
    blocks = [b for b in blocks if b]

    rendered = []
    for index, rows in enumerate(blocks):
        title = None
        first = rows[0]
        only_first_cell = _has_value(ws, first, 1) and not any(
            _has_value(ws, first, c) for c in range(2, n_cols + 1)
        )
        if index > 0 and only_first_cell and len(rows) > 1:
            title = _clean(ws.cell(first, 1).value)
            rows = rows[1:]
        header_row, body_rows = rows[0], rows[1:]
        last = rows[-1]

        # Columns this block uses, including the width of merged cells.
        width = 0
        for r in rows:
            for c in range(1, n_cols + 1):
                if _has_value(ws, r, c):
                    width = max(width, c + spans.get((r, c), (1, 1))[1] - 1)

        def cell_html(tag: str, r: int, c: int) -> str:
            rowspan, colspan = spans.get((r, c), (1, 1))
            rowspan = min(rowspan, last - r + 1)
            colspan = min(colspan, width - c + 1)
            # The column class styles a cell by its column in the sheet; CSS :first-child
            # would also match cells in rows whose first column is merged from above.
            attrs = f' class="col-{c}"' + (f' rowspan="{rowspan}"' if rowspan > 1 else "") + (
                f' colspan="{colspan}"' if colspan > 1 else ""
            )
            return f"<{tag}{attrs}>{_clean(ws.cell(r, c).value)}</{tag}>"

        def row_html(tag: str, r: int) -> str:
            return "".join(cell_html(tag, r, c) for c in range(1, width + 1) if (r, c) not in covered)

        body = [f"<tr>{cells}</tr>" for cells in (row_html("td", r) for r in body_rows) if cells]
        kind = "spec-table--fields" if index == 0 else "spec-table--lookup"
        table = (
            f'<div class="spec-table-wrap"><table class="spec-table {kind}">'
            f"<thead><tr>{row_html('th', header_row)}</tr></thead>"
            f"<tbody>{''.join(body)}</tbody>"
            "</table></div>"
        )
        rendered.append(f"### {title}\n\n{table}" if title else table)
    return rendered


def _register_markdown(workbook_path: Path) -> str:
    wb = openpyxl.load_workbook(workbook_path, data_only=True)
    parts = [
        # The tables need the width: hide the left menu on this page (the table of contents stays).
        "---",
        "hide:",
        "  - navigation",
        "---",
        "",
        "# Mapping register",
        "",
        "Field-level source-to-target mappings for each OMOP table, generated from "
        f"[`{WORKBOOK}`]({WORKBOOK}) (download the workbook for the original layout). "
        "The SQL under `sql/omop/` is the executable source of truth if the two differ.",
        "",
    ]
    for ws in wb.worksheets:
        parts += [f"## {ws.title}", ""]
        for table in _sheet_tables(ws):
            parts += [table, ""]
    return "\n".join(parts)


def on_files(files, config):
    workbook_path = Path(config["docs_dir"]) / WORKBOOK
    files.append(
        File.generated(config, REGISTER_PAGE, content=_register_markdown(workbook_path))
    )
    return files


def on_page_markdown(markdown, page, config, files):
    return _OUTSIDE_DOCS_LINK.sub(lambda m: f"]({REPO_BLOB}{m.group(1)})", markdown)
