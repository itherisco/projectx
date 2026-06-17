"""
ExternalAPIs — External data service integrations for Itheris

Provides:
- Weather (OpenWeatherMap, WeatherAPI)
- News (NewsAPI, RSS feeds)
- Stocks (Alpha Vantage, Yahoo Finance)
- Wikipedia (REST API)
- General web search
"""

module ExternalAPIs

using HTTP
using JSON
using Dates
using Logging

export
    # Configuration
    ExternalAPIConfig, WeatherProvider, NewsProvider, StockProvider,
    # Weather
    get_current_weather, get_forecast, get_alerts,
    # News
    get_top_headlines, search_news, get_news_sources,
    # Stocks
    get_stock_quote, get_stock_history, search_stocks,
    # Wikipedia
    search_wikipedia, get_wikipedia_summary, get_wikipedia_page,
    # Web search
    web_search, web_search_duckduckgo,
    # Utilities
    format_weather, format_stock, format_news

@enum WeatherProvider openweathermap weatherapi visualcrossing
@enum NewsProvider newsapi gnews rss_feeds
@enum StockProvider alphavantage yahoofinance fmp

mutable struct ExternalAPIConfig
    # Weather
    weather_provider::WeatherProvider
    weather_api_key::String
    weather_units::String  # metric, imperial
    
    # News
    news_provider::NewsProvider
    news_api_key::String
    news_language::String
    
    # Stocks
    stock_provider::StockProvider
    stock_api_key::String
    
    # Wikipedia
    wikipedia_language::String
    
    # Web search
    search_provider::String
    
    # Rate limiting
    requests_per_minute::Int
    cache_duration_minutes::Int
end

function default_external_config()::ExternalAPIConfig
    ExternalAPIConfig(
        openweathermap,
        get(ENV, "OPENWEATHER_API_KEY", ""),
        "metric",
        
        newsapi,
        get(ENV, "NEWSAPI_KEY", ""),
        "en",
        
        alphavantage,
        get(ENV, "ALPHAVANTAGE_API_KEY", ""),
        
        "en",
        "duckduckgo",
        
        60,
        10
    )
end

# ============================================================================
# WEATHER API
# ============================================================================

"""
     get_current_weather(config::ExternalAPIConfig, city::String;
                             lat::Union{Float64,Nothing}=nothing,
                             lon::Union{Float64,Nothing}=nothing)::Dict{String,Any}
"""
function get_current_weather(config::ExternalAPIConfig, city::String;
                             lat::Union{Float64,Nothing}=nothing,
                             lon::Union{Float64,Nothing}=nothing)::Dict{String,Any}
    # SECURITY: Block in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @warn "[MOCK] Weather request blocked - offline mode enabled"
        return Dict("error" => "offline_mock_active")
    end
    
    if config.weather_provider == openweathermap
        return weather_openweathermap(config, city; lat=lat, lon=lon, endpoint="weather")
    else
        return weather_weatherapi(config, city; current=true)
    end
end

function get_forecast(config::ExternalAPIConfig, city::String; days::Int=5)::Dict{String,Any}
    if config.weather_provider == openweathermap
        return weather_openweathermap(config, city; endpoint="forecast", cnt=days * 8)
    else
        return weather_weatherapi(config, city; forecast_days=days)
    end
end

function weather_openweathermap(config::ExternalAPIConfig, city::String;
                              lat::Union{Float64,Nothing}=nothing,
                              lon::Union{Float64,Nothing}=nothing,
                              endpoint::String="weather",
                              cnt::Int=0)::Dict{String,Any}
    
    isempty(config.weather_api_key) && error("OpenWeatherMap API key not configured")
    
    if lat !== nothing && lon !== nothing
        url = "https://api.openweathermap.org/data/2.5/$(endpoint)?lat=$(lat)&lon=$(lon)&units=$(config.weather_units)&appid=$(config.weather_api_key)"
    else
        url = "https://api.openweathermap.org/data/2.5/$(endpoint)?q=$(HTTP.escapeuri(city))&units=$(config.weather_units)&appid=$(config.weather_api_key)"
    end
    
    cnt > 0 && (url *= "&cnt=$(cnt)")
    
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        if endpoint == "weather"
            return Dict(
                "city" => get(data, "name", city),
                "temperature" => get(get(data, "main", Dict()), "temp", 0.0),
                "feels_like" => get(get(data, "main", Dict()), "feels_like", 0.0),
                "humidity" => get(get(data, "main", Dict()), "humidity", 0),
                "pressure" => get(get(data, "main", Dict()), "pressure", 0),
                "description" => get(get(data, "weather", [Dict()])[1], "description", ""),
                "wind_speed" => get(get(data, "wind", Dict()), "speed", 0.0),
                "visibility" => get(data, "visibility", 0),
                "timestamp" => Dates.unix2datetime(get(data, "dt", 0))
            )
        else
            # Forecast
            forecasts = Dict{String,Any}[]
            for item in get(data, "list", [])
                push!(forecasts, Dict(
                    "datetime" => get(item, "dt_txt", ""),
                    "temperature" => get(get(item, "main", Dict()), "temp", 0.0),
                    "description" => get(get(get(item, "weather", [Dict()])[1], "description", "")),
                    "humidity" => get(get(item, "main", Dict()), "humidity", 0)
                ))
            end
            
            return Dict(
                "city" => get(get(data, "city", Dict()), "name", city),
                "forecasts" => forecasts
            )
        end
        
    catch e
        @error "Weather fetch failed" error=e
        return Dict("error" => "Failed to fetch weather")
    end
end

function weather_weatherapi(config::ExternalAPIConfig, city::String;
                          current::Bool=true, forecast_days::Int=0)::Dict{String,Any}
    
    isempty(config.weather_api_key) && error("WeatherAPI key not configured")
    
    url = "http://api.weatherapi.com/v1/"
    
    if current
        url *= "current.json?key=$(config.weather_api_key)&q=$(HTTP.escapeuri(city))"
    else
        url *= "forecast.json?key=$(config.weather_api_key)&q=$(HTTP.escapeuri(city))&days=$(forecast_days)"
    end
    
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        if current
            current_data = get(data, "current", Dict())
            location = get(data, "location", Dict())
            
            return Dict(
                "city" => get(location, "name", city),
                "temperature" => get(current_data, "temp_c", 0.0),
                "feels_like" => get(current_data, "feelslike_c", 0.0),
                "humidity" => get(current_data, "humidity", 0),
                "description" => get(get(current_data, "condition", Dict()), "text", ""),
                "wind_speed" => get(current_data, "wind_kph", 0.0),
                "timestamp" => now()
            )
        else
            return Dict(
                "city" => get(get(data, "location", Dict()), "name", city),
                "forecasts" => [Dict(
                    "date" => get(day, "date", ""),
                    "max_temp" => get(get(day, "day", Dict()), "maxtemp_c", 0.0),
                    "min_temp" => get(get(day, "day", Dict()), "mintemp_c", 0.0),
                    "description" => get(get(get(day, "day", Dict()), "condition", Dict()), "text", "")
                ) for day in get(get(data, "forecast", Dict()), "forecastday", [])]
            )
        end
        
    catch e
        @error "WeatherAPI fetch failed" error=e
        return Dict("error" => "Failed to fetch weather")
    end
end

function format_weather(weather::Dict{String,Any})::String
    if haskey(weather, "error")
        return "Weather data unavailable: $(weather["error"])"
    end
    
    city = get(weather, "city", "Unknown")
    temp = get(weather, "temperature", 0.0)
    desc = get(weather, "description", "unknown")
    feels_like = get(weather, "feels_like", temp)
    humidity = get(weather, "humidity", 0)
    wind = get(weather, "wind_speed", 0.0)
    
    result = "Weather in $city: $desc, $(round(temp, digits=1))°C"
    
    if abs(feels_like - temp) > 2
        result *= " (feels like $(round(feels_like, digits=1))°C)"
    end
    
    result *= ", humidity $(humidity)%, wind $(round(wind, digits=1)) km/h"
    
    return result
end

# ============================================================================
# NEWS API
# ============================================================================

"""
     get_top_headlines(config::ExternalAPIConfig;
                           country::String="us",
                           category::Union{String,Nothing}=nothing,
                           sources::Vector{String}=String[],
                           query::String="",
                           page_size::Int=20)::Vector{Dict{String,Any}}
"""
function get_top_headlines(config::ExternalAPIConfig;
                           country::String="us",
                           category::Union{String,Nothing}=nothing,
                           sources::Vector{String}=String[],
                           query::String="",
                           page_size::Int=20)::Vector{Dict{String,Any}}
    # SECURITY: Block in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @warn "[MOCK] News request blocked - offline mode enabled"
        return Dict{String,Any}[Dict("error" => "offline_mock_active")]
    end
    
    if config.news_provider == newsapi
        return news_newsapi(config; country=country, category=category, 
                          sources=sources, query=query, page_size=page_size, endpoint="top-headlines")
    else
        return news_gnews(config; country=country, category=category, query=query, page_size=page_size)
    end
end

function search_news(config::ExternalAPIConfig, query::String;
                    from_date::Union{Date,Nothing}=nothing,
                    to_date::Union{Date,Nothing}=nothing,
                    sort_by::String="relevancy",
                    page_size::Int=20)::Vector{Dict{String,Any}}
    
    if config.news_provider == newsapi
        return news_newsapi(config; query=query, from_date=from_date, to_date=to_date,
                          sort_by=sort_by, page_size=page_size, endpoint="everything")
    else
        return news_gnews(config; query=query, page_size=page_size)
    end
end

function news_newsapi(config::ExternalAPIConfig;
                     country::String="us",
                     category::Union{String,Nothing}=nothing,
                     sources::Vector{String}=String[],
                     query::String="",
                     from_date::Union{Date,Nothing}=nothing,
                     to_date::Union{Date,Nothing}=nothing,
                     sort_by::String="publishedAt",
                     page_size::Int=20,
                     endpoint::String="top-headlines")::Vector{Dict{String,Any}}
    
    isempty(config.news_api_key) && error("NewsAPI key not configured")
    
    url = "https://newsapi.org/v2/$(endpoint)?apiKey=$(config.news_api_key)&pageSize=$(page_size)&language=$(config.news_language)"
    
    if endpoint == "top-headlines"
        url *= "&country=$(country)"
        category !== nothing && (url *= "&category=$(category)")
        !isempty(sources) && (url *= "&sources=$(join(sources, ','))")
    else
        !isempty(query) && (url *= "&q=$(HTTP.escapeuri(query))")
        from_date !== nothing && (url *= "&from=$(Dates.format(from_date, "yyyy-mm-dd"))")
        to_date !== nothing && (url *= "&to=$(Dates.format(to_date, "yyyy-mm-dd"))")
        url *= "&sortBy=$(sort_by)"
    end
    
    try
        response = HTTP.get(url; timeout=15.0)
        data = JSON.parse(String(response.body))
        
        articles = Dict{String,Any}[]
        for article in get(data, "articles", [])
            push!(articles, Dict(
                "title" => get(article, "title", ""),
                "description" => get(article, "description", ""),
                "url" => get(article, "url", ""),
                "source" => get(get(article, "source", Dict()), "name", ""),
                "published_at" => get(article, "publishedAt", ""),
                "author" => get(article, "author", ""),
                "content" => get(article, "content", "")
            ))
        end
        
        return articles
        
    catch e
        @error "News fetch failed" error=e
        return Dict{String,Any}[]
    end
end

function news_gnews(config::ExternalAPIConfig;
                   country::String="us",
                   category::Union{String,Nothing}=nothing,
                   query::String="",
                   page_size::Int=20)::Vector{Dict{String,Any}}
    
    isempty(config.news_api_key) && error("GNews API key not configured")
    
    url = "https://gnews.io/api/v4/top-headlines?apikey=$(config.news_api_key)&country=$(country)&max=$(page_size)"
    !isempty(query) && (url *= "&q=$(HTTP.escapeuri(query))")
    category !== nothing && (url *= "&category=$(category)")
    
    try
        response = HTTP.get(url; timeout=15.0)
        data = JSON.parse(String(response.body))
        
        articles = Dict{String,Any}[]
        for article in get(data, "articles", [])
            push!(articles, Dict(
                "title" => get(article, "title", ""),
                "description" => get(article, "description", ""),
                "url" => get(article, "url", ""),
                "source" => get(get(article, "source", Dict()), "name", ""),
                "published_at" => get(article, "publishedAt", "")
            ))
        end
        
        return articles
        
    catch e
        @error "GNews fetch failed" error=e
        return Dict{String,Any}[]
    end
end

function format_news(articles::Vector{Dict{String,Any}}; max_articles::Int=5)::String
    isempty(articles) && return "No news articles found."
    
    result = "Top headlines:\n"
    
    for (i, article) in enumerate(articles[1:min(max_articles, length(articles))])
        title = get(article, "title", "No title")
        source = get(article, "source", "Unknown")
        result *= "$(i). $(title) [$(source)]\n"
    end
    
    return result
end

# ============================================================================
# STOCKS API
# ============================================================================

"""
     get_stock_quote(config::ExternalAPIConfig, symbol::String)::Dict{String,Any}
"""
function get_stock_quote(config::ExternalAPIConfig, symbol::String)::Dict{String,Any}
    # SECURITY: Block in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @warn "[MOCK] Stock request blocked - offline mode enabled"
        return Dict("error" => "offline_mock_active")
    end
    
    if config.stock_provider == alphavantage
        return stock_alphavantage(config, symbol; function_type="GLOBAL_QUOTE")
    else
        return stock_yahoo(config, symbol)
    end
end

function get_stock_history(config::ExternalAPIConfig, symbol::String;
                          period::String="1mo")::Vector{Dict{String,Any}}
    # This would require a more complex API call
    # Simplified version returns empty
    return Dict{String,Any}[]
end

function stock_alphavantage(config::ExternalAPIConfig, symbol::String;
                           function_type::String="GLOBAL_QUOTE")::Dict{String,Any}
    isempty(config.stock_api_key) && error("Alpha Vantage API key not configured")
    url = "https://www.alphavantage.co/query?function=$(function_type)&symbol=$(symbol)&apikey=$(config.stock_api_key)"
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        quote_data = get(data, "Global Quote", Dict())
        
        return Dict(
            "symbol" => get(quote_data, "01. symbol", symbol),
            "price" => parse(Float64, get(quote_data, "05. price", "0")),
            "change" => parse(Float64, get(quote_data, "09. change", "0")),
            "change_percent" => parse(Float64, replace(get(quote_data, "10. change percent", "0%"), "%" => "")),
            "volume" => parse(Int, get(quote_data, "06. volume", "0")),
            "latest_trading_day" => get(quote_data, "07. latest trading day", "")
        )
    catch e
        @error "Stock fetch failed" error=e
        return Dict("error" => "Failed to fetch stock data")
    end
end

function stock_yahoo(config::ExternalAPIConfig, symbol::String)::Dict{String,Any}
    # Yahoo Finance requires cookie handling, simplified here
    # In production, would use yfinance Python library via PyCall
    
    try
        # Quick quote endpoint (unofficial)
        url = "https://query1.finance.yahoo.com/v8/finance/chart/$(symbol)?interval=1d&range=1d"
        
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        result = get(data, "chart", Dict())
        meta = get(get(result, "result", [Dict()])[1], "meta", Dict())
        
        return Dict(
            "symbol" => symbol,
            "price" => get(meta, "regularMarketPrice", 0.0),
            "currency" => get(meta, "currency", "USD")
        )
        
    catch e
        @error "Yahoo stock fetch failed" error=e
        return Dict("error" => "Failed to fetch stock data")
    end
end

function format_stock(stock_data)
    if haskey(stock_data, "error")
        return "Stock data unavailable: $(stock_data["error"])"
    end
    
    symbol = get(stock_data, "symbol", "Unknown")
    price = get(stock_data, "price", 0.0)
    change = get(stock_data, "change", 0.0)
    change_pct = get(stock_data, "change_percent", 0.0)
    
    change_str = change >= 0 ? "+$(round(change, digits=2))" : "$(round(change, digits=2))"
    pct_str = change_pct >= 0 ? "+$(round(change_pct, digits=2))%" : "$(round(change_pct, digits=2))%"
    
    return "$symbol: \$$price ($(change_str), $(pct_str))"
end

# ============================================================================
# WIKIPEDIA API
# ============================================================================

"""
     search_wikipedia(query::String; language::String="en", limit::Int=10)::Vector{Dict{String,Any}}
"""
function search_wikipedia(query::String; language::String="en", limit::Int=10)::Vector{Dict{String,Any}}
    # SECURITY: Block in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @warn "[MOCK] Wikipedia request blocked - offline mode enabled"
        return Dict{String,Any}[Dict("error" => "offline_mock_active")]
    end
    
    url = "https://$(language).wikipedia.org/w/api.php?action=query&list=search&srsearch=$(HTTP.escapeuri(query))&srlimit=$(limit)&format=json"
    
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        results = Dict{String,Any}[]
        for item in get(get(data, "query", Dict()), "search", [])
            push!(results, Dict(
                "title" => get(item, "title", ""),
                "snippet" => strip_tags(get(item, "snippet", "")),
                "pageid" => get(item, "pageid", 0),
                "url" => "https://$(language).wikipedia.org/wiki/$(HTTP.escapeuri(get(item, "title", "")))"
            ))
        end
        
        return results
        
    catch e
        @error "Wikipedia search failed" error=e
        return Dict{String,Any}[]
    end
end

function get_wikipedia_summary(title::String; language::String="en")::Dict{String,Any}
    url = "https://$(language).wikipedia.org/api/rest_v1/page/summary/$(HTTP.escapeuri(title))"
    
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        return Dict(
            "title" => get(data, "titles", Dict())["display"],
            "extract" => get(data, "extract", ""),
            "description" => get(data, "description", ""),
            "thumbnail" => get(get(data, "thumbnail", Dict()), "source", nothing),
            "url" => get(data, "content_urls", Dict())["desktop"]["page"]
        )
        
    catch e
        @error "Wikipedia summary failed" error=e
        return Dict("error" => "Failed to get summary")
    end
end

function get_wikipedia_page(title::String; language::String="en")::Dict{String,Any}
    url = "https://$(language).wikipedia.org/w/api.php?action=parse&page=$(HTTP.escapeuri(title))&prop=text&format=json"
    
    try
        response = HTTP.get(url; timeout=10.0)
        data = JSON.parse(String(response.body))
        
        parse_data = get(data, "parse", Dict())
        
        return Dict(
            "title" => get(parse_data, "title", title),
            "html" => get(get(parse_data, "text", Dict()), "*", ""),
            "pageid" => get(parse_data, "pageid", 0)
        )
        
    catch e
        @error "Wikipedia page fetch failed" error=e
        return Dict("error" => "Failed to get page")
    end
end

# ============================================================================
# WEB SEARCH
# ============================================================================

function web_search_duckduckgo(query::String; max_results::Int=10)::Vector{Dict{String,Any}}
    # DuckDuckGo HTML interface (no API key needed)
    url = "https://html.duckduckgo.com/html/?q=$(HTTP.escapeuri(query))"
    
    try
        response = HTTP.get(url; timeout=15.0, 
                           headers=["User-Agent" => "Mozilla/5.0 (compatible; ItherisBot/1.0)"])
        html = String(response.body)
        
        # Simple regex extraction (production would use proper HTML parsing)
        results = Dict{String,Any}[]
        
        # Extract result titles and URLs
        for m in eachmatch(r"<a rel=\"nofollow\" class=\"result__a\" href=\"([^\"]+)\">([^<]+)</a>", html)
            push!(results, Dict(
                "title" => strip_tags(m.captures[2]),
                "url" => m.captures[1],
                "snippet" => ""
            ))
            
            length(results) >= max_results && break
        end
        
        return results
        
    catch e
        @error "Web search failed" error=e
        return Dict{String,Any}[]
    end
end

function web_search(config::ExternalAPIConfig, query::String; max_results::Int=10)::Vector{Dict{String,Any}}
    if config.search_provider == "duckduckgo"
        return web_search_duckduckgo(query; max_results=max_results)
    else
        return web_search_duckduckgo(query; max_results=max_results)
    end
end

# ============================================================================
# UTILITIES
# ============================================================================

function strip_tags(html::String)::String
    # Simple HTML tag removal
    result = replace(html, r"<[^>]+>" => "")
    result = replace(result, "&quot;" => "\"")
    result = replace(result, "&amp;" => "&")
    result = replace(result, "&lt;" => "<")
    result = replace(result, "&gt;" => ">")
    result
end

end # module ExternalAPIs
