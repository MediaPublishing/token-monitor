# Provider marks

These assets identify connected third-party services, not Token Monitor itself.
All marks remain property of their respective owners. No endorsement is implied.
The app loads them locally, without sending requests to logo services.

- `openai.pdf`: OpenAI's Blossom symbol, converted from SVG to vector PDF without changing its geometry.
  [Brand guidelines](https://openai.com/brand/).
  [Source record](https://commons.wikimedia.org/wiki/File:OpenAI_logo_2025_(symbol).svg).
  [Source SVG](https://upload.wikimedia.org/wikipedia/commons/6/66/OpenAI_logo_2025_%28symbol%29.svg).
  Black/white template presentation follows the system appearance.
- `claude.pdf`: Claude Spark, Clay, from the original SVG in the
  [Anthropic press kit](https://www.anthropic.com/press-kit), downloaded 2026-10-12.
  Converted to vector PDF; original color and geometry retained.
- `opencode.pdf` and `opencode-dark.pdf`: light/dark OpenCode symbols from the
  [official brand assets](https://opencode.ai/brand), mirrored in
  [anomalyco/opencode](https://github.com/anomalyco/opencode/tree/dev/packages/console/app/src/asset/brand).
  Converted to vector PDF, no path changes. The deliberately blocky brand geometry is retained.
  Its redundant opaque-white full-bounds mask is omitted to prevent SVG-to-PDF raster fallback;
  clipping, logo paths, colors and viewBox are unchanged.

Original source downloads are not bundled. PDFs contain vector paths, not raster images.
Gemini and Grok: Lobe Icons (@lobehub/icons-static-svg, MIT), original
[Gemini](https://cdn.jsdelivr.net/npm/@lobehub/icons-static-svg/icons/gemini-color.svg)
and [Grok](https://cdn.jsdelivr.net/npm/@lobehub/icons-static-svg/icons/grok.svg)
paths converted with the same tool. Grok follows the system appearance.
They use an 18-point longest edge and render through native NSImageView at the display's backing scale.
Conversion: `rsvg-convert --format pdf --width 24 --keep-aspect-ratio` at the default 96 dpi;
OpenCode uses `--height 24` instead. No AI redrawing, runtime downloads or new app dependency.

## Lobe Icons license (Gemini and Grok paths)

MIT License

Copyright (c) 2023 LobeHub

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
