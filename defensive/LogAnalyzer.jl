module LogAnalyzer

using Dates
using Sockets: IPAddr

export LogPattern, LogEntry, AnalysisResult, LogSummary
export parse_log_line, parse_log_file, extract_errors, extract_ips
export analyze_log_frequency, detect_error_patterns, get_error_statistics
export create_log_summary, filter_logs_by_level, filter_logs_by_time
export search_logs, count_occurrences

mutable struct LogPattern
    name::String
    pattern::Regex
    level::String
    description::String
end

mutable struct LogEntry
    timestamp::DateTime
    level::String
    source::String
    message::String
    raw_line::String
    parsed::Bool
end

mutable struct AnalysisResult
    pattern_name::String
    matches::Vector{LogEntry}
    count::Int
    first_occurrence::DateTime
    last_occurrence::DateTime
end

mutable struct LogSummary
    total_lines::Int
    error_count::Int
    warning_count::Int
    info_count::Int
    debug_count::Int
    unique_sources::Int
    time_range::Tuple{DateTime,DateTime}
end

const COMMON_PATTERNS = [
    LogPattern("ISO8601", r"(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})", "timestamp", "ISO timestamp"),
    LogPattern("Apache", r"\[(\d{2}/\w{3}/\d{4}:\d{2}:\d{2}:\d{2})\]", "timestamp", "Apache log format"),
    LogPattern("Nginx", r"(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})", "timestamp", "Nginx log format"),
    LogPattern("Syslog", r"(\w{3}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})", "timestamp", "Syslog format")
]

mutable struct LogAnalyzer
    patterns::Vector{LogPattern}
    entries::Vector{LogEntry}
    parsed_successfully::Bool
end

const GLOBAL_ANALYZER = LogAnalyzer(COMMON_PATTERNS, LogEntry[], true)

function parse_log_line(line::String)::LogEntry
    ts = now()
    level = "INFO"
    source = "unknown"
    message = line
    parsed = false
    
    timestamp_patterns = [
        r"(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})",
        r"\[(\d{2}/\w{3}/\d{4}:\d{2}:\d{2}:\d{2})\]",
        r"(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})"
    ]
    
    for pattern in timestamp_patterns
        m = match(pattern, line)
        if m !== nothing
            try
                ts_str = replace(m.captures[1], "[" => "", "]" => "")
                ts = DateTime(ts_str, "yyyy-mm-dd HH:MM:SS")
            catch
                try
                    ts = DateTime(ts_str, "dd/uuu/yyyy HH:MM:SS")
                catch
                    ts = now()
                end
            end
            parsed = true
            break
        end
    end
    
    level_match = match(r"\[(\w+)\]", line)
    if level_match !== nothing
        level = uppercase(level_match.captures[1])
    else
        for lvl in ["ERROR", "WARN", "WARNING", "INFO", "DEBUG", "CRITICAL", "FATAL"]
            if occursin(lvl, uppercase(line))
                level = lvl
                break
            end
        end
    end
    
    source_match = match(r"(\w+)\[(\d+)\]", line)
    if source_match !== nothing
        source = source_match.captures[1]
    end
    
    message_start = findfirst(!isspace, line)
    if message_start !== nothing && message_start > 1
        message = strip(line[min(length(line), message_start):end])
    end
    
    return LogEntry(ts, level, source, message, line, parsed)
end

function parse_log_file(file_path::String)::Vector{LogEntry}
    if !isfile(file_path)
        return LogEntry[]
    end
    
    content = read(file_path, String)
    lines = split(content, '\n')
    entries = LogEntry[]
    
    for line in lines
        if !isempty(strip(line))
            push!(entries, parse_log_line(line))
        end
    end
    
    return entries
end

function parse_log_file(analyzer::LogAnalyzer, file_path::String)::Vector{LogEntry}
    entries = parse_log_file(file_path)
    append!(analyzer.entries, entries)
    return entries
end

function extract_errors(entries::Vector{LogEntry})
    return filter(e -> e.level in ["ERROR", "CRITICAL", "FATAL", "WARN", "WARNING"], entries)
end

function extract_ips(entries::Vector{LogEntry})
    ips = IPAddr[]
    ip_pattern = r"(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})"
    for entry in entries
        for m in eachmatch(ip_pattern, entry.raw_line)
            try
                push!(ips, parse(IPAddr, m.captures[1]))
            catch
                continue
            end
        end
    end
    return unique(ips)
end

function filter_logs_by_level(entries::Vector{LogEntry}, levels::Vector{String})
    levels_upper = [uppercase(l) for l in levels]
    return filter(e -> e.level in levels_upper, entries)
end

function filter_logs_by_time(entries::Vector{LogEntry}, start_time::DateTime, end_time::DateTime)
    return filter(e -> start_time <= e.timestamp <= end_time, entries)
end

function search_logs(entries::Vector{LogEntry}, query::String)
    pattern = Regex(query, "i")
    return filter(e -> occursin(pattern, e.message) || occursin(pattern, e.raw_line), entries)
end

function count_occurrences(entries::Vector{LogEntry}, pattern::Regex)
    return sum(1 for e in entries if occursin(pattern, e.message) || occursin(pattern, e.raw_line))
end

function analyze_log_frequency(entries::Vector{LogEntry})
    hourly = Dict{Int,Int}()
    for e in entries
        hour = hour(e.timestamp)
        hourly[hour] = get(hourly, hour, 0) + 1
    end
    return hourly
end

function detect_error_patterns(entries::Vector{LogEntry})
    errors = extract_errors(entries)
    patterns = Dict{String,Int}()
    
    for e in errors
        words = split(lowercase(e.message))
        for word in words
            if length(word) > 4
                patterns[word] = get(patterns, word, 0) + 1
            end
        end
    end
    
    sorted = sort(collect(patterns), by=last, rev=true)
    return sorted[1:min(10, end)]
end

function get_error_statistics(entries::Vector{LogEntry})
    total = length(entries)
    if total == 0
        return Dict{Symbol,Any}()
    end
    
    levels = Dict{String,Int}()
    for e in entries
        levels[e.level] = get(levels, e.level, 0) + 1
    end
    
    return Dict{Symbol,Any}(
        :total => total,
        :error_count => get(levels, "ERROR", 0) + get(levels, "CRITICAL", 0) + get(levels, "FATAL", 0),
        :warning_count => get(levels, "WARN", 0) + get(levels, "WARNING", 0),
        :info_count => get(levels, "INFO", 0),
        :debug_count => get(levels, "DEBUG", 0),
        :error_rate => (get(levels, "ERROR", 0) + get(levels, "CRITICAL", 0)) / total
    )
end

function create_log_summary(entries::Vector{LogEntry})
    if isempty(entries)
        return LogSummary(0, 0, 0, 0, 0, 0, (now(), now()))
    end
    
    error_count = sum(1 for e in entries if e.level in ["ERROR", "CRITICAL", "FATAL"])
    warning_count = sum(1 for e in entries if e.level in ["WARN", "WARNING"])
    info_count = sum(1 for e in entries if e.level == "INFO")
    debug_count = sum(1 for e in entries if e.level == "DEBUG")
    
    sources = unique(e.source for e in entries)
    timestamps = [e.timestamp for e in entries]
    
    return LogSummary(
        length(entries),
        error_count,
        warning_count,
        info_count,
        debug_count,
        length(sources),
        (minimum(timestamps), maximum(timestamps))
    )
end

end