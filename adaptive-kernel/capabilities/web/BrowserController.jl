module BrowserController

using HTTP
using JSON
using Dates

export BrowserCapability, WebPage, WebAction, navigate_to, search_web, extract_content

# ============================================================================
# Data Structures
# ============================================================================

struct WebPage
    url::String
    title::String
    content::String
    links::Vector{String}
    headers::Dict{String,String}
    status_code::Int
    load_time::Float64
end

@enum WebActionType begin
    ACTION_NAVIGATE
    ACTION_CLICK
    ACTION_SCROLL
    ACTION_SEARCH
    ACTION_BACK
    ACTION_REFRESH
    ACTION_DOWNLOAD
end

struct WebAction
    type::WebActionType
    target::String
    parameters::Dict{String,Any}
end

mutable struct BrowserCapability
    # State
    history::Vector{String}
    current_page::Union{WebPage,Nothing}
    bookmarks::Dict{String,String}
    
    # Learning
    successful_paths::Vector{Vector{WebAction}}
    search_history::Vector{String}
    
    # Configuration
    timeout::Int
    max_redirects::Int
    user_agent::String
    
    function BrowserCapability()
        return new(
            String[],
            nothing,
            Dict{String,String}(),
            Vector{WebAction}[],
            String[],
            30,  # timeout seconds
            5,   # max redirects
            "Itheris-Bot/1.0 (Julia; Research Assistant)"
        )
    end
end

# ============================================================================
# Web Navigation
# ============================================================================

function navigate_to(browser::BrowserCapability, url::String)::WebPage
    # Normalize URL
    if !startswith(url, "http://") && !startswith(url, "https://")
        url = "https://" * url
    end
    
    println("   🌐 Navigating to: $url")
    
    try
        start_time = time()
        
        # Make HTTP request
        response = HTTP.get(url, 
            timeout=browser.timeout,
            redirect=true,
            max_redirects=browser.max_redirects,
            headers=["User-Agent" => browser.user_agent]
        )
        
        load_time = time() - start_time
        
        # Extract content
        html_content = String(response.body)
        title = extract_title(html_content)
        links = extract_links(html_content, url)
        
        # Convert to readable text
        text_content = html_to_text(html_content)
        
        page = WebPage(
            url,
            title,
            text_content,
            links,
            Dict(response.headers),
            response.status,
            load_time
        )
        
        # Update state
        browser.current_page = page
        push!(browser.history, url)
        
        println("   ✅ Loaded: $title ($(round(load_time, digits=2))s)")
        
        return page
        
    catch e
        println("   ❌ Failed to load $url: $e")
        return WebPage(url, "Error", "", String[], Dict(), 0, 0.0)
    end
end

function search_web(browser::BrowserCapability, query::String)::Vector{WebPage}
    println("   🔍 Searching for: $query")
    
    push!(browser.search_history, query)
    
    # Use DuckDuckGo HTML version (no API key needed)
    search_url = "https://html.duckduckgo.com/html/?q=" * HTTP.URIs.escapeuri(query)
    
    results = WebPage[]
    
    try
        response = HTTP.get(search_url,
            timeout=browser.timeout,
            headers=["User-Agent" => browser.user_agent]
        )
        
        html_content = String(response.body)
        
        # Extract search results
        result_links = extract_search_results(html_content)
        
        println("   📊 Found $(length(result_links)) results")
        
        # Navigate to top results (limit to 3 for speed)
        for link in result_links[1:min(3, length(result_links))]
            try
                page = navigate_to(browser, link)
                if page.status_code == 200
                    push!(results, page)
                end
                sleep(0.5)  # Be polite
            catch
                # Skip failed pages
            end
        end
        
    catch e
        println("   ❌ Search failed: $e")
    end
    
    return results
end

function extract_content(browser::BrowserCapability, selector::String="")::String
    if browser.current_page === nothing
        return ""
    end
    
    page = browser.current_page
    content = page.content
    
    if isempty(selector)
        # Return full content (truncated)
        max_len = 5000
        if length(content) > max_len
            return content[1:max_len] * "\n... [truncated]"
        end
        return content
    else
        # Would implement selector-based extraction with proper HTML parsing
        return content
    end
end

# ============================================================================
# Web Actions
# ============================================================================

function execute_action(browser::BrowserCapability, action::WebAction)::Bool
    println("   🎯 Executing: $(action.type) on $(action.target)")
    
    success = try
        if action.type == ACTION_NAVIGATE
            navigate_to(browser, action.target)
            true
        elseif action.type == ACTION_BACK
            go_back(browser)
        elseif action.type == ACTION_REFRESH
            if browser.current_page !== nothing
                navigate_to(browser, browser.current_page.url)
            end
            true
        elseif action.type == ACTION_SEARCH
            search_web(browser, action.target)
            true
        else
            println("   ⚠️  Action type not fully implemented: $(action.type)")
            false
        end
    catch e
        println("   ❌ Action failed: $e")
        false
    end
    
    return success
end

function go_back(browser::BrowserCapability)::Bool
    if length(browser.history) < 2
        println("   ⚠️  No previous page in history")
        return false
    end
    
    # Remove current page
    pop!(browser.history)
    
    # Navigate to previous
    prev_url = browser.history[end]
    navigate_to(browser, prev_url)
    
    return true
end

function bookmark(browser::BrowserCapability, name::String, url::String="")
    if isempty(url) && browser.current_page !== nothing
        url = browser.current_page.url
    end
    
    browser.bookmarks[name] = url
    println("   🔖 Bookmarked '$name' -> $url")
end

# ============================================================================
# HTML Processing
# ============================================================================

function extract_title(html::String)::String
    # Simple regex extraction
    m = match(r"<title[^>]*>([^<]*)</title>"i, html)
    if m !== nothing
        return strip(m.captures[1])
    end
    return "Untitled"
end

function extract_links(html::String, base_url::String)::Vector{String}
    links = String[]
    
    # Find all href attributes
    for m in eachmatch(r"href=\"([^\"]+)\""i, html)
        link = m.captures[1]
        
        # Make absolute URL
        if startswith(link, "http")
            push!(links, link)
        elseif startswith(link, "/")
            # Relative to domain
            base = match(r"https?://[^/]+", base_url)
            if base !== nothing
                push!(links, base.match * link)
            end
        end
    end
    
    return unique(links)
end

function extract_search_results(html::String)::Vector{String}
    links = String[]
    
    # Extract result links from DuckDuckGo HTML
    for m in eachmatch(r"<a[^>]+href=\"([^\"]+)\"[^>]*class=\"[^\"]*result[^\"]*\"", html)
        link = m.captures[1]
        if startswith(link, "http")
            push!(links, link)
        end
    end
    
    # Also try alternate pattern
    for m in eachmatch(r"<a[^>]+href=\"([^\"]+)\"[^>]*>[^<]*<[^>]*class=\"result\"", html)
        link = m.captures[1]
        if startswith(link, "http")
            push!(links, link)
        end
    end
    
    return unique(links)
end

function html_to_text(html::String)::String
    # Very basic HTML to text conversion
    text = html
    
    # Remove script and style content
    text = replace(text, r"<script[^>]*>.*?</script>"is => "")
    text = replace(text, r"<style[^>]*>.*?</style>"is => "")
    
    # Replace common tags with newlines
    text = replace(text, r"<br\s*/?>"i => "\n")
    text = replace(text, r"</p>"i => "\n\n")
    text = replace(text, r"</div>"i => "\n")
    text = replace(text, r"</h[1-6]>"i => "\n\n")
    text = replace(text, r"</li>"i => "\n")
    text = replace(text, r"</tr>"i => "\n")
    text = replace(text, r"</td>"i => " ")
    
    # Remove all remaining tags
    text = replace(text, r"<[^>]+>" => "")
    
    # Decode common HTML entities
    text = replace(text, "&amp;" => "&")
    text = replace(text, "&lt;" => "<")
    text = replace(text, "&gt;" => ">")
    text = replace(text, "&quot;" => "\"")
    text = replace(text, "&nbsp;" => " ")
    text = replace(text, "&copy;" => "©")
    
    # Clean up whitespace
    text = replace(text, r"\n\s*\n\s*\n" => "\n\n")
    text = strip(text)
    
    return text
end

# ============================================================================
# Learning from Web
# ============================================================================

function learn_from_page(browser::BrowserCapability, page::WebPage)::Dict{String,Any}
    println("   🧠 Learning from: $(page.title)")
    
    # Extract key information
    content_summary = summarize_text(page.content, 500)
    
    # Identify key terms (simplified)
    key_terms = extract_key_terms(page.content)
    
    # Store learning
    learning = Dict{String,Any}(
        "url" => page.url,
        "title" => page.title,
        "summary" => content_summary,
        "key_terms" => key_terms,
        "links_count" => length(page.links),
        "learned_at" => string(now())
    )
    
    println("   ✅ Extracted $(length(key_terms)) key terms")
    
    return learning
end

function summarize_text(text::String, max_len::Int)::String
    sentences = split(text, r"[.!?]+\s*")
    
    summary = ""
    for sentence in sentences
        if length(summary) + length(sentence) < max_len
            summary *= sentence * ". "
        else
            break
        end
    end
    
    return strip(summary)
end

function extract_key_terms(text::String)::Vector{String}
    # Very simple term extraction (would use NLP in real implementation)
    words = split(lowercase(text), r"\W+")
    
    # Filter for meaningful words (length > 4, not common)
    common_words = Set(["about", "above", "after", "again", "against", "being", "before", "below", "between", "during", "through", "would", "could", "should", "their", "there", "these", "those", "where", "which", "while", "this", "that", "with", "from", "have", "they", "will", "been", "your", "when", "them", "than", "them", "then", "into", "over", "also", "back", "only", "know", "take", "year", "good", "some", "come", "make", "well", "were", "said", "each", "very", "just", "look", "turn", "here", "went", "tell", "call", "find", "time", "more", "what", "word", "long", "than", "them", "well", "were", "said", "each", "very", "just", "look", "turn", "here", "went", "tell", "call", "find", "time", "more", "what", "word", "long", "than", "them", "well", "were", "said", "each", "very", "just", "look", "turn", "here", "went", "tell", "call", "find", "time", "more", "what", "word", "long"])
    
    term_counts = Dict{String,Int}()
    for word in words
        if length(word) > 4 && !(word in common_words)
            term_counts[word] = get(term_counts, word, 0) + 1
        end
    end
    
    # Get top terms
    sorted_terms = sort(collect(term_counts), by=x->x[2], rev=true)
    return [term for (term, count) in sorted_terms[1:min(10, length(sorted_terms))]]
end

# ============================================================================
# Utility Functions
# ============================================================================

function format_page(page::WebPage)::String
    lines = [
        "📄 Web Page: $(page.title)",
        "   URL: $(page.url)",
        "   Status: $(page.status_code)",
        "   Load time: $(round(page.load_time, digits=2))s",
        "   Links found: $(length(page.links))",
        "",
        "   Content preview:"
    ]
    
    # Show first 500 chars
    preview = page.content
    if length(preview) > 500
        preview = preview[1:500] * "..."
    end
    
    push!(lines, "   " * preview)
    
    return join(lines, "\n")
end

end # module
