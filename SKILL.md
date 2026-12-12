---
name: csv-jl
description: Use and maintain CSV.jl 1.0, including its reader, writer, diagnostics, Tables.jl integration, compatibility checks, and release checks.
---

# Using CSV.jl

Load CSV.jl and call its APIs through the package namespace. The package does
not export its entry points.

```julia
using CSV

file = CSV.File("input.csv")
CSV.write("output.csv", file)
```

Use `CSV.read(source, sink)` for a Tables.jl sink, `CSV.Rows` for row access,
`CSV.Chunks` for stable-schema batches, and `CSV.lazy` when values should parse
only on access. `CSV.Rows(source; schema=Tables.Schema(names, types))` and
`CSV.File(source; schema)` check the source against a known schema and return
rows or columns of exactly those types; both work in programs compiled with
`juliac --trim`. Call `CSV.problems(file)` after a recovering read, pass
`on_error=:warn` for one summary warning, or `on_error=:error` for fail-fast
behavior (`CSV.ParseError`).

Text columns use `DataStrings.DataString` by default. Pass `stringtype=String` when
the result must own each string. Pooling is independent and is off by default.

Use `records = CSV.Records(source; delim=',')` for lossless, variable-width
records with byte and line ranges. For the default table reader's inferred
values, build `t = CSV.typedrecords(records)` from the full source with the
same dialect. Index by source record number. The first nonblank record is
the header. It and blank records return `nothing`. Each data row exposes
`row.record`, its table `row.rownumber`, and `row.values` for present fields
within the header width. Use `t[i, j]` for missing trailing fields and
`row.record` for extra fields. Pin a revision containing the API until release.

For repository work, read `AGENTS.md` before editing.

For exact numeric columns, load DataDecimals and supply
`types=Dict(:amount => DataDecimals.Decimal64{2})`. CSV does not infer decimal
types.
