module ContentExtractor

using JSON
using Dates

export ContentExtractCapability, ExtractedContent, extract_article, extract_table, extract_code

# ============================================================================
# Data Structures
# ============================================================================

struct ExtractedContent
    content_type::String  # "article", "table", "code", "list", "data"
    title::String
    content::String
    metadata::Dict{String,Any}
    extracted_at::DateTime
end

mutable struct ContentExtractCapability
    # Extraction templates
    templates::Dict{String,Dict{String,String}}
    
    # Extracted content history
    history::Vector{ExtractedContent}
    
    # Configuration
    max_content_length::Int
    min_content_length::Int
    
    function ContentExtractCapability()
        templates = Dict{String,Dict{String,String}}()
        
        # Common content templates
        templates["article"] = Dict(
            "title" => "h1, .article-title, .post-title",
            "content" => "article, .article-content, .post-content, main",
            "author" => ".author, .byline, [rel='author']",
            "date" => ".date, .published, time"
        )
        
        templates["documentation"] = Dict(
            "title" => "h1",
            "content" => ".docs-content, .markdown-body, article",
            "code" => "pre, code, .highlight"
        )
        
        templates["table"] = Dict(
            "table" => "table",
            "headers" => "th",
            "rows" => "tr"
        )
        
        return new(
            templates,
            ExtractedContent[],
            50000,  # max length
            100     # min length
        )
    end
end

# ============================================================================
# Content Extraction
# ============================================================================

function extract_article(extractor::ContentExtractCapability, html::String, url::String="")::ExtractedContent
    title = extract_title_from_html(html)
    content = extract_main_content(html)
    
    # Clean content
    content = clean_content(content)
    
    # Extract metadata
    metadata = Dict{String,Any}()
    metadata["url"] = url
    metadata["word_count"] = length(split(content))
    metadata["source"] = extract_domain(url)
    
    article = ExtractedContent(
        "article",
        title,
        content,
        metadata,
        now()
    )
    
    push!(extractor.history, article)
    
    return article
end

function extract_table(extractor::ContentExtractCapability, html::String)::Vector{Dict{String,Any}}
    tables = []
    
    # Simple table extraction using regex
    for table_html in extract_html_tables(html)
        headers = extract_table_headers(table_html)
        rows = extract_table_rows(table_html)
        
        table_data = Dict{String,Any}(
            "headers" => headers,
            "rows" => rows,
            "row_count" => length(rows),
            "column_count" => length(headers)
        )
        
        push!(tables, table_data)
    end
    
    return tables
end

function extract_code(extractor::ContentExtractCapability, html::String)::Vector{Dict{String,String}}
    code_blocks = []
    
    # Extract code blocks
    for m in eachmatch(r"<code[^>]*>(.*?)</code>"is, html)
        code = clean_html(m.captures[1])
        if length(code) > 10  # Meaningful code only
            push!(code_blocks, Dict(
                "code" => code,
                "language" => "unknown",
                "length" => length(code)
            ))
        end
    end
    
    # Also try pre blocks
    for m in eachmatch(r"<pre[^>]*>(.*?)</pre>"is, html)
        code = clean_html(m.captures[1])
        if length(code) > 10
            push!(code_blocks, Dict(
                "code" => code,
                "language" => "unknown",
                "length" => length(code)
            ))
        end
    end
    
    return code_blocks
end

# ============================================================================
# Structured Data Extraction
# ============================================================================

function extract_structured_data(extractor::ContentExtractCapability, content::String)::Dict{String,Any}
    data = Dict{String,Any}()
    
    # Extract key-value pairs (simplified)
    for line in split(content, '\n')
        # Match "Key: Value" pattern
        m = match(r"^([^:]+):\s*(.+)$", line)
        if m !== nothing
            key = strip(m.captures[1])
            value = strip(m.captures[2])
            
            # Try to parse as number
            num = tryparse(Float64, value)
            if num !== nothing
                data[key] = num
            else
                data[key] = value
            end
        end
    end
    
    return data
end

function extract_list(extractor::ContentExtractCapability, html::String)::Vector{String}
    items = []
    
    # Extract list items
    for m in eachmatch(r"<li[^>]*>(.*?)</li>"is, html)
        item = clean_html(m.captures[1])
        if !isempty(item)
            push!(items, item)
        end
    end
    
    return items
end

# ============================================================================
# HTML Processing Helpers
# ============================================================================

function extract_title_from_html(html::String)::String
    m = match(r"<h1[^>]*>(.*?)</h1>"is, html)
    if m !== nothing
        return clean_html(m.captures[1])
    end
    
    m = match(r"<title[^>]*>(.*?)</title>"is, html)
    if m !== nothing
        return clean_html(m.captures[1])
    end
    
    return "Untitled"
end

function extract_main_content(html::String)::String
    # Try to find main content area
    for pattern in [
        r"<article[^>]*>(.*?)</article>"is,
        r"<main[^>]*>(.*?)</main>"is,
        r"<div[^>]*class=['\"][^'\"]*content[^'\"]*['\"][^>]*>(.*?)</div>"is,
        r"<div[^>]*class=['\"][^'\"]*article[^'\"]*['\"][^>]*>(.*?)</div>"is,
    ]
        m = match(pattern, html)
        if m !== nothing
            return m.captures[1]
        end
    end
    
    # Fallback: use body
    m = match(r"<body[^>]*>(.*?)</body>"is, html)
    if m !== nothing
        return m.captures[1]
    end
    
    return html
end

function clean_content(content::String)::String
    # Remove remaining tags
    content = replace(content, r"<script[^>]*>.*?</script>"is => "")
    content = replace(content, r"<style[^>]*>.*?</style>"is => "")
    content = replace(content, r"<[^>]+>" => " ")
    
    # Clean up whitespace
    content = replace(content, r"\s+" => " ")
    content = replace(content, r"\n\s*\n+" => "\n\n")
    
    # Decode entities
    content = replace(content, "&amp;" => "&")
    content = replace(content, "&lt;" => "<")
    content = replace(content, "&gt;" => ">")
    content = replace(content, "&quot;" => "\"")
    content = replace(content, "&#39;" => "'")
    content = replace(content, "&nbsp;" => " ")
    
    return strip(content)
end

function extract_html_tables(html::String)::Vector{String}
    tables = []
    for m in eachmatch(r"<table[^>]*>(.*?)</table>"is, html)
        push!(tables, m.captures[1])
    end
    return tables
end

function extract_table_headers(table_html::String)::Vector{String}
    headers = []
    for m in eachmatch(r"<th[^>]*>(.*?)</th>"is, table_html)
        push!(headers, clean_html(m.captures[1]))
    end
    return headers
end

function extract_table_rows(table_html::String)::Vector{Vector{String}}
    rows = []
    for row_match in eachmatch(r"<tr[^>]*>(.*?)</tr>"is, table_html)
        row_html = row_match.captures[1]
        cells = []
        for m in eachmatch(r"<t[dh][^>]*>(.*?)</t[dh]>"is, row_html)
            push!(cells, clean_html(m.captures[1]))
        end
        if !isempty(cells)
            push!(rows, cells)
        end
    end
    return rows
end

function clean_html(html::AbstractString)::String
    text = replace(String(html), r"<[^>]+>" => "")
    text = replace(text, "&amp;" => "&")
    text = replace(text, "&lt;" => "<")
    text = replace(text, "&gt;" => ">")
    text = replace(text, "&quot;" => "\"")
    text = replace(text, "&#39;" => "'")
    text = strip(text)
    return text
end

function extract_domain(url::String)::String
    m = match(r"https?://([^/]+)", url)
    if m !== nothing
        return m.captures[1]
    end
    return ""
end

# ============================================================================
# Knowledge Building
# ============================================================================

function build_knowledge_base(extractor::ContentExtractCapability)::Dict{String,Any}
    knowledge = Dict{String,Any}()
    
    for content in extractor.history
        # Extract key terms and concepts
        if content.content_type == "article"
            key_terms = extract_key_terms(content.content)
            
            for term in key_terms
                if !haskey(knowledge, term)
                    knowledge[term] = []
                end
                push!(knowledge[term], Dict(
                    "source" => content.metadata["url"],
                    "title" => content.title,
                    "context" => find_context(content.content, term)
                ))
            end
        end
    end
    
    return knowledge
end

function extract_key_terms(content::String)::Vector{String}
    words = split(lowercase(content), r"\W+")
    
    # Filter for meaningful words
    term_counts = Dict{String,Int}()
    for word in words
        if length(word) > 5 && is_valid_term(word)
            term_counts[word] = get(term_counts, word, 0) + 1
        end
    end
    
    # Get top terms
    sorted = sort(collect(term_counts), by=x->x[2], rev=true)
    return [term for (term, count) in sorted[1:min(20, length(sorted))]]
end

function is_valid_term(word::String)::Bool
    # Filter out common words and invalid terms
    common = Set(["about", "above", "after", "would", "could", "should", "their", "there", "these", "those"])
    return !(word in common)
end

function find_context(content::String, term::String)::String
    # Find sentence containing term
    for sentence in split(content, r"[.!?]+")
        if occursin(term, lowercase(sentence))
            context = strip(sentence)
            if length(context) > 200
                context = context[1:200] * "..."
            end
            return context
        end
    end
    return ""
end

# ============================================================================
# Utility Functions
# ============================================================================

function format_extracted(content::ExtractedContent)::String
    url = get(content.metadata, "url", "unknown")
    word_count = get(content.metadata, "word_count", 0)
    lines = [
        "📄 " * uppercase(content.content_type) * ": " * content.title,
        "   Source: " * url,
        "   Words: " * string(word_count),
        "   Extracted: " * string(content.extracted_at),
        "",
        "   Content preview (first 300 chars):"
    ]
    
    preview = content.content
    if length(preview) > 300
        preview = preview[1:300] * "..."
    end
    push!(lines, "   " * preview)
    
    return join(lines, "\n")
end

end # module
