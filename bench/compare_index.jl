# julia --project=test bench/compare_index.jl /path/to/previous/revision
# Export the previous commit with git archive. Both revisions run interleaved
# in this process, after warmup, on fresh identically seeded public fixtures.
using CSV, Random, Printf

module PreviousRevision
    include(joinpath(abspath(ARGS[1]), "src", "CSV.jl"))
    CSV.__init__()
end

function fixture(n, seed)
    rng = MersenneTwister(seed)
    ids = rand(rng, 1:999999, n)
    labels = ["group$(rand(rng, 1:8))" for _ in 1:n]
    table = (; id=ids, label=labels)
    io = IOBuffer()
    println(io, "id,label")
    for i in 1:n
        println(io, ids[i], ',', labels[i])
    end
    return take!(io), table
end

function rowchecksum(rows)
    result = 0
    for row in rows
        result += ncodeunits(row[1]) + ncodeunits(row[2])
    end
    return result
end

function operations(m)
    return (
        ("eager", (bytes, table) -> m.File(bytes; parallel=false, chunkbytes=4096)),
        ("rows", (bytes, table) -> rowchecksum(m.Rows(bytes; parallel=false, chunkbytes=4096))),
        ("pool", (bytes, table) -> m.File(bytes; pool=true, parallel=false, chunkbytes=4096)),
        ("write", (bytes, table) -> position(m.write(IOBuffer(), table; ntasks=1))),
    )
end

function comparecase(name, before, after, input; samples=7)
    before(input(1)...)
    after(input(1)...)
    times = [Inf, Inf]
    allocations = [typemax(Int), typemax(Int)]
    operations = (before, after)
    for sample in 1:samples
        for revision in (isodd(sample) ? (1, 2) : (2, 1))
            args = input(sample)
            GC.gc()
            result = @timed operations[revision](args...)
            times[revision] = min(times[revision], result.time)
            allocations[revision] = min(allocations[revision], result.bytes)
        end
    end
    for (revision, label) in enumerate(("previous", "candidate"))
        @printf("%s,%s,%.3f,%d\n", name, label, 1000times[revision], allocations[revision])
    end
end

println("case,revision,min_ms,min_allocated_bytes")
for ((name, before), (_, after)) in zip(operations(PreviousRevision.CSV), operations(CSV))
    comparecase(name, before, after, seed -> fixture(20000, seed))
end

for n in (2048, 4096, 8192, 16384)
    makeinput(seed) = (Vector{UInt8}(codeunits(repeat("x,y\n", n) *
                                            join(fill("wide", n), ',') * "\n")),)
    before = bytes -> PreviousRevision.CSV.index(bytes; parallel=false, chunkbytes=64)
    after = bytes -> CSV.index(bytes; parallel=false, chunkbytes=64)
    comparecase("ragged-index-$n", before, after, makeinput)
end
