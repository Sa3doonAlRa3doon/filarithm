# Filarithm open-source implementation audit

Audit date: 2026-12-01

This audit inspected the current repository contents and the actual source trees
of the reference projects listed in the product brief. No external source code
was copied into Filarithm and no GitHub changes were pushed.

## License and maintenance decision

| Project | Observed license | Decision |
| --- | --- | --- |
| [SnipSnap](https://github.com/bluegene37/snipsnap) | MIT | Architecture reference for Windows.Media.Ocr, high-DPI capture, region cropping, and offline lifecycle handling. |
| [Small Hours Print Cost Calculator](https://github.com/smallhours-tools/print-cost-calculator) | MIT | Adopted its slicer-corpus testing approach and wipe-tower interpretation in an independent Dart implementation. |
| [Spoolman](https://github.com/Donkie/Spoolman) | MIT | Data-model reference for physical spool identity and remaining-weight tracking; Filarithm keeps its existing local FIFO allocator. |
| [PowerToys](https://github.com/microsoft/PowerToys) | MIT | Windows OCR and capture behavior reference only; its Windows app stack is not a suitable Flutter dependency. |
| [Print Cost Calculator](https://github.com/KINGdeusX/Print-Cost-Calculator) | MIT | Import and pricing UX reference only. |
| [Prusa G-code Metadata](https://github.com/prusa3d/gcode-metadata) | LGPL-2.1 | Parser behavior reference only; no Python/LGPL code is bundled. |
| [Creality Print](https://github.com/CrealityOfficial/CrealityPrint) | AGPL-3.0 | Behavioral and metadata reference only. No AGPL code is included. |
| [PolymagicPrice](https://github.com/RPHobbyist/PolymagicPrice) | AGPL-3.0 | Feature reference only. No AGPL code is included. |
| [Moonraker](https://github.com/Arksine/moonraker) | GPL-3.0 | Metadata/API reference only. No GPL code is included. |
| [Flutter 3D Controller](https://github.com/m-r-davari/flutter_3d_controller) | MIT | Rendering capability reference; Filarithm retains its existing model importer/viewer. |

SnipSnap and Small Hours were active at audit time, with commits dated
2026-12-01 and 2026-11-30 respectively. Spoolman also had a 2026-11-30 commit.
The AGPL/GPL projects were deliberately kept outside the MIT implementation.

## Implemented from the audit

### Native Windows OCR with fallback

Filarithm now exposes an optional `filarithm/windows_ocr` method channel backed
by the Windows `Windows.Media.Ocr` API. It runs recognition off the UI thread,
reports missing OCR language packs clearly, and drops in-flight replies safely
when the window closes. The Dart service uses this channel first on Windows and
falls back to the existing offline Tesseract path when the native recognizer is
unavailable. Android continues to use offline ML Kit and Ubuntu continues to
use Tesseract.

### Standard wipe-tower metadata

PrusaSlicer and OrcaSlicer can emit:

```text
; total filament used [g] = 68.66
; total filament used for wipe tower [g] = 47.82
```

Filarithm now splits that into 20.84 g model material and 47.82 g purge
material while billing exactly 68.66 g once. Multi-tool `filament used [g]`
lists remain the billing total, with an informational warning that the wipe
tower is already included. This prevents both underbilling and double charging.

The behavior is covered by a regression test in
`test/core/parser/gcode_parser_test.dart` and remains compatible with the
existing model/purge fields, Cura conversion, bounded streaming fallback, and
Creality fixtures.

## Deliberate non-integrations

- Tesseract remains the deterministic offline fallback, with an explicit
  `FILARITHM_TESSERACT_PATH` override. The native Windows channel is optional
  and does not change the Android/Linux OCR paths, parser, or pricing layers.
- Creality Print, PolymagicPrice, and Moonraker source is not linked into the
  MIT binary because their licenses are AGPL/GPL. Their metadata behavior is
  validated through Filarithm fixtures and the supplied Creality screenshot.

## Verification

- Parser regression suite: all tests passed, including the new wipe-tower case.
- Full Flutter suite and analyzer are the release gates for the final build.
- The supplied Creality screenshot is a regression input for OCR headline
  extraction: 14h 15m and 524.05 g, with line-type rows excluded from spool
  totals.
- GitHub was not modified.
