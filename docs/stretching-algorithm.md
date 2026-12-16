# Stretching

## Linear stack retention

The stack renderer keeps its existing sRGB preview and additionally writes the
stack result as interleaved RGBA IEEE 754 half-floats (`RGBAh`) in extended
linear sRGB. The half-float pixels are cached separately from the rendered
preview. Stretch operations always read this retained source, so changing a
method or applying it repeatedly never stretches an earlier 8-bit result.

All methods produce a same-size display image. Non-finite samples become zero,
the alpha channel is kept valid, and the final display conversion is performed
by Core Image. Processing runs away from the main actor. iOS checks available
memory before allocating full-resolution outputs.

## Transfer functions

The transfer functions are applied to each linear RGB channel independently.

### Midtones Transfer Function

The midpoint parameter `m` is clamped to `0.001...0.999`:

`MTF(x, m) = ((m - 1) * x) / (((2 * m - 1) * x) - m)`

Values below `m = 0.5` lift the shadows. The input and result are clamped to
`0...1` for the display output.

### Asinh

The strength `a` is clamped to `0.001...100`:

`Asinh(x, a) = asinh(a * x) / asinh(a)`

This keeps zero and white fixed while lifting faint values.

### Histogram transformation

The processor builds a 4096-bin luminance histogram over finite, nontransparent
pixels. Black and white points select the lower and upper cumulative
percentiles. The selected luminance interval is mapped to `0...1`; a flat
histogram maps black to black and nonzero flat input to white.

### Local contrast

Local contrast uses Core Image's unsharp mask, with adjustable radius and
intensity. It is an edge/detail enhancement, not local histogram equalization
or CLAHE.

## Display and permanent modes

The AutoStretch switch for the source-photo steps downsamples only the display
preview (maximum dimension 2048) and never changes imported image data.
Permanent Stretch is available with the completed stack. It previews from and
exports to a new display image, while the original linear half-float stack stays
cached and is used again when parameters change or the project is reopened.
