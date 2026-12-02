# Run with `julia --project=test bench/records.jl`. Inputs are generated afresh
# before each timed read; no rectangular materialization or fixture I/O is timed.
using CSV, Random, Printf

function raggedbytes(n)
    rng = MersenneTwister(72431)
    io = IOBuffer()
    for i in 1:n
        if i == n ÷ 2
            println(io, join(rand(rng, 1:999, n), ','))
        end
        println(io, rand(rng, 1:999), ",text")
    end
    return take!(io)
end

function consume(records)
    total = 0
    for record in records, value in record
        ismissing(value) || (total += ncodeunits(value))
    end
    return total
end

function measure_records()
    consume(CSV.Records(raggedbytes(128); parallel=false))
    println("chunkbytes,records,input_bytes,actual_fields,retained_bytes,build_ms,build_allocated_bytes,read_ms,read_allocated_bytes")
    for chunkbytes in (64, 1 << 23), n in (2048, 4096, 8192, 16384, 32768)
        bestbuild = bestread = Inf
        buildbytes = readbytes = typemax(Int)
        retained = inputbytes = fields = 0
        for _ in 1:7
            bytes = raggedbytes(n)
            GC.gc()
            build = @timed CSV.Records(bytes; parallel=false, chunkbytes)
            read = @timed consume(build.value)
            bestbuild = min(bestbuild, build.time)
            bestread = min(bestread, read.time)
            buildbytes = min(buildbytes, build.bytes)
            readbytes = min(readbytes, read.bytes)
            retained = Base.summarysize(build.value)
            inputbytes = length(bytes)
            fields = sum(length, build.value)
        end
        @printf("%d,%d,%d,%d,%d,%.3f,%d,%.3f,%d\n", chunkbytes, n + 1, inputbytes, fields,
                retained, 1000bestbuild, buildbytes, 1000bestread, readbytes)
    end
end

measure_records()
