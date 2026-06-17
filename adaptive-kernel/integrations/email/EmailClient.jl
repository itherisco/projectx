"""
EmailClient — Gmail and SMTP email integration for Itheris

Provides:
- Gmail API integration (OAuth2, read/send/label)
- Generic SMTP client
- Email summarization via LLM
- Attachment handling
- Draft management
"""

module EmailClient

using HTTP
using JSON
using Base64
using Dates
using UUIDs
using Logging
using SQLite

export
    # Types
    EmailConfig, EmailMessage, EmailThread, EmailAttachment,
    GmailClient, SMTPClient,
    # Configuration
    EmailProvider,
    # Gmail API
    authenticate_gmail!, refresh_token!, is_authenticated,
    list_messages, get_message, send_message, delete_message,
    list_threads, get_thread,
    create_draft, send_draft, delete_draft,
    modify_labels, list_labels,
    # SMTP
    send_smtp_email,
    # Summarization
    summarize_email, summarize_thread,
    # Search
    search_emails, build_search_query,
    # Batch
    batch_archive, batch_label, batch_delete

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    EmailProvider — Supported email providers
"""
@enum EmailProvider gmail smtp_generic outlook yahoo

"""
    EmailConfig — Email configuration
"""
mutable struct EmailConfig
    provider::EmailProvider
    
    # Gmail settings
    gmail_client_id::String
    gmail_client_secret::String
    gmail_redirect_uri::String
    gmail_access_token::String
    gmail_refresh_token::String
    gmail_token_expiry::DateTime
    
    # SMTP settings
    smtp_host::String
    smtp_port::Int
    smtp_username::String
    smtp_password::String
    smtp_use_tls::Bool
    smtp_from_email::String
    smtp_from_name::String
    
    # General
    database_path::String
    max_results::Int
    cache_duration_minutes::Int
    auto_summarize::Bool
end

"""
    default_email_config() -> EmailConfig

Create default email configuration from environment.
"""
function default_email_config()::EmailConfig
    EmailConfig(
        gmail,
        get(ENV, "GMAIL_CLIENT_ID", ""),
        get(ENV, "GMAIL_CLIENT_SECRET", ""),
        "http://127.0.0.1:8080/oauth/callback",
        "",
        get(ENV, "GMAIL_REFRESH_TOKEN", ""),
        DateTime(1),
        
        get(ENV, "SMTP_HOST", ""),
        parse(Int, get(ENV, "SMTP_PORT", "587")),
        get(ENV, "SMTP_USERNAME", ""),
        get(ENV, "SMTP_PASSWORD", ""),
        true,
        get(ENV, "SMTP_FROM_EMAIL", ""),
        get(ENV, "SMTP_FROM_NAME", "ITHERIS Assistant"),
        
        joinpath(@__DIR__, "..", "..", "persistence", "email.db"),
        100,
        60,
        true
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    EmailAddress — Email address with optional display name
"""
struct EmailAddress
    address::String
    name::Union{String,Nothing}
end

Base.show(io::IO, addr::EmailAddress) = 
    addr.name === nothing ? print(io, addr.address) : print(io, "$(addr.name) <$(addr.address)>")

"""
    EmailAttachment — Email attachment
"""
struct EmailAttachment
    filename::String
    mime_type::String
    size_bytes::Int
    data::Union{Vector{UInt8},Nothing}
    attachment_id::Union{String,Nothing}  # Gmail attachment ID
    content_id::Union{String,Nothing}
end

"""
    EmailMessage — Email message
"""
struct EmailMessage
    id::String
    thread_id::String
    history_id::String
    labels::Vector{String}
    snippet::String
    payload::Dict{String,Any}
    
    # Parsed fields
    subject::String
    from::EmailAddress
    to::Vector{EmailAddress}
    cc::Vector{EmailAddress}
    bcc::Vector{EmailAddress}
    reply_to::Union{EmailAddress,Nothing}
    date::DateTime
    body_text::String
    body_html::String
    attachments::Vector{EmailAttachment}
    
    # Metadata
    is_read::Bool
    is_draft::Bool
    is_sent::Bool
    is_starred::Bool
    is_important::Bool
    is_trash::Bool
    is_spam::Bool
end

"""
    EmailThread — Email conversation thread
"""
struct EmailThread
    id::String
    history_id::String
    subject::String
    messages::Vector{EmailMessage}
    snippet::String
    participants::Set{String}
    last_updated::DateTime
end

"""
    GmailClient — Gmail API client
"""
mutable struct GmailClient
    config::EmailConfig
    authenticated::Bool
    cache_db::Union{SQLite.DB,Nothing}
    refresh_failed::Bool  # Circuit-breaker: prevent repeated refresh attempts
end

"""
    SMTPClient — SMTP email client
"""
mutable struct SMTPClient
    config::EmailConfig
    connected::Bool
end

# ============================================================================
# GMAIL AUTHENTICATION
# ============================================================================

"""
    GmailClient(config::EmailConfig) -> GmailClient

Create Gmail client with configuration.
"""
function GmailClient(config::EmailConfig)::GmailClient
    # Initialize cache database
    db = SQLite.DB(config.database_path)
    
    # Create tables
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS email_cache (
            id TEXT PRIMARY KEY,
            thread_id TEXT,
            subject TEXT,
            from_address TEXT,
            received_at TEXT,
            body_preview TEXT,
            labels TEXT,
            cached_at TEXT
        )
    """)
    
    SQLite.execute(db, """
        CREATE TABLE IF NOT EXISTS email_summaries (
            message_id TEXT PRIMARY KEY,
            summary TEXT,
            key_points TEXT,
            action_items TEXT,
            generated_at TEXT
        )
""")
     
    client = GmailClient(config, false, db, false)
     
    client
end

"""
    get_auth_url(client::GmailClient) -> String

Get Gmail OAuth2 authorization URL.
"""
function get_auth_url(client::GmailClient)::String
    scopes = "https://www.googleapis.com/auth/gmail.modify https://www.googleapis.com/auth/gmail.send"
    
    "https://accounts.google.com/o/oauth2/v2/auth?" *
    "client_id=$(client.config.gmail_client_id)&" *
    "redirect_uri=$(client.config.gmail_redirect_uri)&" *
    "response_type=code&" *
    "scope=$(HTTP.escapeuri(scopes))&" *
    "access_type=offline&" *
    "prompt=consent"
end

"""
    authenticate_gmail!(client::GmailClient, auth_code::String) -> Bool

Exchange authorization code for tokens.
"""
function authenticate_gmail!(client::GmailClient, auth_code::String)::Bool
    # SECURITY: Skip in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @info "Gmail authentication skipped - offline mode enabled"
        return false
    end
    url = "https://oauth2.googleapis.com/token"
    
    body = JSON.json(Dict(
        "code" => auth_code,
        "client_id" => client.config.gmail_client_id,
        "client_secret" => client.config.gmail_client_secret,
        "redirect_uri" => client.config.gmail_redirect_uri,
        "grant_type" => "authorization_code"
    ))
    
    try
        response = HTTP.post(url, ["Content-Type" => "application/json"], body; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        client.config.gmail_access_token = result["access_token"]
        client.config.gmail_refresh_token = get(result, "refresh_token", "")
        expires_in = get(result, "expires_in", 3600)
        client.config.gmail_token_expiry = now() + Second(expires_in)
        client.authenticated = true
        
        @info "Gmail authentication successful"
        return true
        
    catch e
        @error "Gmail authentication failed" error=e
        return false
    end
end

"""
    refresh_token!(client::GmailClient) -> Bool

Refresh Gmail access token.
"""
function refresh_token!(client::GmailClient)::Bool
    # SECURITY: Skip in offline mode
    if get(ENV, "JULIA_OFFLINE", "false") == "true"
        @info "Gmail token refresh skipped - offline mode enabled"
        return false
    end
    
    isempty(client.config.gmail_refresh_token) && return false
    
    url = "https://oauth2.googleapis.com/token"
    
    body = JSON.json(Dict(
        "refresh_token" => client.config.gmail_refresh_token,
        "client_id" => client.config.gmail_client_id,
        "client_secret" => client.config.gmail_client_secret,
        "grant_type" => "refresh_token"
    ))
    
    try
        response = HTTP.post(url, ["Content-Type" => "application/json"], body; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        client.config.gmail_access_token = result["access_token"]
        expires_in = get(result, "expires_in", 3600)
        client.config.gmail_token_expiry = now() + Second(expires_in)
        client.authenticated = true
        
        @info "Gmail token refreshed"
        return true
        
    catch e
        @error "Token refresh failed" error=e
        client.authenticated = false
        return false
    end
end

"""
    is_authenticated(client::GmailClient) -> Bool

Check if client is authenticated and token valid.
"""
function is_authenticated(client::GmailClient)::Bool
    if !client.authenticated
        isempty(client.config.gmail_refresh_token) && return false
        # Circuit-breaker: don't retry refresh if already failed
        client.refresh_failed && return false
        result = refresh_token!(client)
        !result && (client.refresh_failed = true)
        return result
    end
    
    if now() > client.config.gmail_token_expiry
        return refresh_token!(client)
    end
    
    return true
end

"""
    ensure_auth!(client::GmailClient)
"""
function ensure_auth!(client::GmailClient)
    !is_authenticated(client) && error("Gmail authentication required")
end

"""
    auth_headers(client::GmailClient) -> Vector{Pair{String,String}}
"""
function auth_headers(client::GmailClient)::Vector{Pair{String,String}}
    ensure_auth!(client)
    [
        "Authorization" => "Bearer $(client.config.gmail_access_token)",
        "Content-Type" => "application/json"
    ]
end

# ============================================================================
# GMAIL API - MESSAGES
# ============================================================================

"""
    list_messages(client::GmailClient; 
                  max_results::Int=100,
                  query::String="",
                  label_ids::Vector{String}=String[],
                  include_spam_trash::Bool=false) -> Vector{Dict{String,Any}}

List messages matching criteria.
"""
function list_messages(client::GmailClient;
                       max_results::Int=100,
                       query::String="",
                       label_ids::Vector{String}=String[],
                       include_spam_trash::Bool=false)::Vector{Dict{String,Any}}
    ensure_auth!(client)
    
    # Build URL
    params = String[]
    push!(params, "maxResults=$max_results")
    !isempty(query) && push!(params, "q=$(HTTP.escapeuri(query))")
    !isempty(label_ids) && push!(params, "labelIds=$(join(label_ids, ','))")
    include_spam_trash && push!(params, "includeSpamTrash=true")
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/messages"
    !isempty(params) && (url = url * "?" * join(params, "&"))
    
    response = HTTP.get(url, auth_headers(client); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    get(result, "messages", Dict{String,Any}[])
end

"""
    get_message(client::GmailClient, message_id::String; 
                format::String="full") -> EmailMessage

Get full message details.
"""
function get_message(client::GmailClient, message_id::String;
                     format::String="full")::EmailMessage
    ensure_auth!(client)
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/messages/$(message_id)?format=$format"
    
    response = HTTP.get(url, auth_headers(client); timeout=30.0)
    data = JSON.parse(String(response.body))
    
    parse_message(data)
end

"""
    parse_message(data::Dict{String,Any}) -> EmailMessage
"""
function parse_message(data::Dict{String,Any})::EmailMessage
    payload = get(data, "payload", Dict{String,Any}())
    headers = Dict{String,String}()
    
    for h in get(payload, "headers", [])
        headers[get(h, "name", "")] = get(h, "value", "")
    end
    
    # Parse addresses
    from = parse_address(get(headers, "From", ""))
    to = parse_address_list(get(headers, "To", ""))
    cc = parse_address_list(get(headers, "Cc", ""))
    bcc = parse_address_list(get(headers, "Bcc", ""))
    reply_to = isempty(get(headers, "Reply-To", "")) ? nothing : parse_address(headers["Reply-To"])
    
    # Parse body
    body_text, body_html, attachments = parse_payload(payload)
    
    # Parse date
    date_str = get(headers, "Date", "")
    msg_date = try
        DateTime(date_str, dateformat"e, d u Y H:M:S z")
    catch
        now()
    end
    
    # Get labels
    labels = String.(get(data, "labelIds", []))
    
    EmailMessage(
        get(data, "id", ""),
        get(data, "threadId", ""),
        string(get(data, "historyId", "0")),
        labels,
        get(data, "snippet", ""),
        payload,
        
        get(headers, "Subject", ""),
        from,
        to,
        cc,
        bcc,
        reply_to,
        msg_date,
        body_text,
        body_html,
        attachments,
        
        "UNREAD" ∉ labels,
        "DRAFT" ∈ labels,
        "SENT" ∈ labels,
        "STARRED" ∈ labels,
        "IMPORTANT" ∈ labels,
        "TRASH" ∈ labels,
        "SPAM" ∈ labels
    )
end

"""
    parse_address(str::String) -> EmailAddress
"""
function parse_address(str::String)::EmailAddress
    # Match "Name" <email@domain.com> or just email@domain.com
    m = match(r"(?:\"?([^\"]+)\"?\s*)?<?([^>]+)>?", str)
    
    if m !== nothing
        name = m.captures[1]
        address = m.captures[2]
        return EmailAddress(address, isempty(name) ? nothing : strip(name))
    end
    
    EmailAddress(str, nothing)
end

"""
    parse_address_list(str::String) -> Vector{EmailAddress}
"""
function parse_address_list(str::String)::Vector{EmailAddress}
    isempty(str) && return EmailAddress[]
    
    # Split by comma, but handle quoted commas
    parts = split(str, r"(?<!\"),(?!\s*\")")
    
    [parse_address(strip(p)) for p in parts if !isempty(strip(p))]
end

"""
    parse_payload(payload::Dict{String,Any}) -> Tuple{String,String,Vector{EmailAttachment}}

Parse message body and attachments from payload.
"""
function parse_payload(payload::Dict{String,Any})::Tuple{String,String,Vector{EmailAttachment}}
    text_body = ""
    html_body = ""
    attachments = EmailAttachment[]
    
    mime_type = get(payload, "mimeType", "")
    
    if startswith(mime_type, "multipart/")
        # Recursively parse parts
        for part in get(payload, "parts", [])
            t, h, a = parse_payload(part)
            !isempty(t) && (text_body = t)
            !isempty(h) && (html_body = h)
            append!(attachments, a)
        end
        
    elseif mime_type == "text/plain"
        data = get(get(payload, "body", Dict()), "data", "")
        text_body = decode_base64url(data)
        
    elseif mime_type == "text/html"
        data = get(get(payload, "body", Dict()), "data", "")
        html_body = decode_base64url(data)
        
    elseif haskey(payload, "filename") && !isempty(payload["filename"])
        # Attachment
        body = get(payload, "body", Dict())
        attachment = EmailAttachment(
            payload["filename"],
            mime_type,
            get(body, "size", 0),
            nothing,  # Data not fetched yet
            get(body, "attachmentId", nothing),
            get(payload, "contentId", nothing)
        )
        push!(attachments, attachment)
    end
    
    (text_body, html_body, attachments)
end

"""
    decode_base64url(str::String) -> String
"""
function decode_base64url(str::String)::String
    # Gmail uses URL-safe base64
    str = replace(str, "-" => "+", "_" => "/")
    # Add padding if needed
    while length(str) % 4 != 0
        str *= "="
    end
    
    try
        String(Base64.base64decode(str))
    catch
        str
    end
end

# ============================================================================
# GMAIL API - SEND
# ============================================================================

"""
    send_message(client::GmailClient, to::Vector{EmailAddress},
                 subject::String, body_text::String, body_html::String="";
                 cc::Vector{EmailAddress}=EmailAddress[],
                 bcc::Vector{EmailAddress}=EmailAddress[],
                 reply_to::Union{EmailAddress,Nothing}=nothing,
                 attachments::Vector{EmailAttachment}=EmailAttachment[],
                 thread_id::Union{String,Nothing}=nothing) -> EmailMessage

Send email message.
"""
function send_message(client::GmailClient, to::Vector{EmailAddress},
                     subject::String, body_text::String, body_html::String="";
                     cc::Vector{EmailAddress}=EmailAddress[],
                     bcc::Vector{EmailAddress}=EmailAddress[],
                     reply_to::Union{EmailAddress,Nothing}=nothing,
                     attachments::Vector{EmailAttachment}=EmailAttachment[],
                     thread_id::Union{String,Nothing}=nothing)::EmailMessage
    ensure_auth!(client)
    
    # Build RFC 2822 message
    msg = build_mime_message(to, subject, body_text, body_html;
                            cc=cc, bcc=bcc, reply_to=reply_to, attachments=attachments)
    
    # Encode for Gmail API
    raw = Base64.base64encode(msg)
    raw = replace(raw, "+" => "-", "/" => "_", "=" => "")
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/messages/send"
    
    body = Dict("raw" => raw)
    thread_id !== nothing && (body["threadId"] = thread_id)
    
    response = HTTP.post(url, auth_headers(client), JSON.json(body); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    # Fetch full message
    get_message(client, result["id"])
end

"""
    build_mime_message(to::Vector{EmailAddress}, subject::String,
                      body_text::String, body_html::String;
                      kwargs...) -> String

Build MIME message for sending.
"""
function build_mime_message(to::Vector{EmailAddress}, subject::String,
                           body_text::String, body_html::String;
                           cc::Vector{EmailAddress}=EmailAddress[],
                           bcc::Vector{EmailAddress}=EmailAddress[],
                           reply_to::Union{EmailAddress,Nothing}=nothing,
                           attachments::Vector{EmailAttachment}=EmailAttachment[])::String
    
    boundary = "----=_Part_$(randstring(20))"
    
    msg = IOBuffer()
    
    # Headers
    write(msg, "To: ", join([string(a) for a in to], ", "), "\r\n")
    !isempty(cc) && write(msg, "Cc: ", join([string(a) for a in cc], ", "), "\r\n")
    !isempty(bcc) && write(msg, "Bcc: ", join([string(a) for a in bcc], ", "), "\r\n")
    reply_to !== nothing && write(msg, "Reply-To: ", string(reply_to), "\r\n")
    write(msg, "Subject: ", subject, "\r\n")
    write(msg, "MIME-Version: 1.0\r\n")
    
    if isempty(attachments)
        # Simple text/html alternative
        boundary_alt = "----=_Part_Alt_$(randstring(20))"
        write(msg, "Content-Type: multipart/alternative; boundary=\"$boundary_alt\"\r\n\r\n")
        
        # Text part
        write(msg, "--$boundary_alt\r\n")
        write(msg, "Content-Type: text/plain; charset=UTF-8\r\n")
        write(msg, "Content-Transfer-Encoding: 7bit\r\n\r\n")
        write(msg, body_text, "\r\n")
        
        if !isempty(body_html)
            write(msg, "--$boundary_alt\r\n")
            write(msg, "Content-Type: text/html; charset=UTF-8\r\n")
            write(msg, "Content-Transfer-Encoding: 7bit\r\n\r\n")
            write(msg, body_html, "\r\n")
        end
        
        write(msg, "--$boundary_alt--\r\n")
    else
        # Mixed content with attachments
        write(msg, "Content-Type: multipart/mixed; boundary=\"$boundary\"\r\n\r\n")
        
        # Body part
        write(msg, "--$boundary\r\n")
        
        if !isempty(body_html)
            boundary_alt = "----=_Part_Alt_$(randstring(20))"
            write(msg, "Content-Type: multipart/alternative; boundary=\"$boundary_alt\"\r\n\r\n")
            
            write(msg, "--$boundary_alt\r\n")
            write(msg, "Content-Type: text/plain; charset=UTF-8\r\n\r\n")
            write(msg, body_text, "\r\n")
            
            write(msg, "--$boundary_alt\r\n")
            write(msg, "Content-Type: text/html; charset=UTF-8\r\n\r\n")
            write(msg, body_html, "\r\n")
            
            write(msg, "--$boundary_alt--\r\n")
        else
            write(msg, "Content-Type: text/plain; charset=UTF-8\r\n\r\n")
            write(msg, body_text, "\r\n")
        end
        
        # Attachments
        for att in attachments
            write(msg, "--$boundary\r\n")
            write(msg, "Content-Type: $(att.mime_type); name=\"$(att.filename)\"\r\n")
            write(msg, "Content-Disposition: attachment; filename=\"$(att.filename)\"\r\n")
            write(msg, "Content-Transfer-Encoding: base64\r\n\r\n")
            
            if att.data !== nothing
                encoded = Base64.base64encode(att.data)
                # Wrap at 76 characters per line
                for i in 1:76:length(encoded)
                    end_idx = min(i + 75, length(encoded))
                    write(msg, encoded[i:end_idx], "\r\n")
                end
            end
        end
        
        write(msg, "--$boundary--\r\n")
    end
    
    String(take!(msg))
end

# ============================================================================
# GMAIL API - THREADS
# ============================================================================

"""
    list_threads(client::GmailClient; 
                 max_results::Int=100,
                 query::String="") -> Vector{Dict{String,Any}}

List email threads.
"""
function list_threads(client::GmailClient;
                       max_results::Int=100,
                       query::String="")::Vector{Dict{String,Any}}
    ensure_auth!(client)
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/threads?maxResults=$max_results"
    !isempty(query) && (url = url * "&q=$(HTTP.escapeuri(query))")
    
    response = HTTP.get(url, auth_headers(client); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    get(result, "threads", Dict{String,Any}[])
end

"""
    get_thread(client::GmailClient, thread_id::String) -> EmailThread

Get full thread with all messages.
"""
function get_thread(client::GmailClient, thread_id::String)::EmailThread
    ensure_auth!(client)
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/threads/$(thread_id)"
    
    response = HTTP.get(url, auth_headers(client); timeout=30.0)
    data = JSON.parse(String(response.body))
    
    messages = EmailMessage[]
    participants = Set{String}()
    
    for m in get(data, "messages", [])
        msg = parse_message(m)
        push!(messages, msg)
        
        push!(participants, msg.from.address)
        for addr in msg.to
            push!(participants, addr.address)
        end
    end
    
    last_msg = isempty(messages) ? nothing : messages[end]
    
    EmailThread(
        thread_id,
        string(get(data, "historyId", "0")),
        last_msg !== nothing ? last_msg.subject : "",
        messages,
        last_msg !== nothing ? last_msg.snippet : "",
        participants,
        last_msg !== nothing ? last_msg.date : now()
    )
end

# ============================================================================
# GMAIL API - LABELS
# ============================================================================

"""
    list_labels(client::GmailClient) -> Vector{Dict{String,Any}}
"""
function list_labels(client::GmailClient)::Vector{Dict{String,Any}}
    ensure_auth!(client)
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/labels"
    
    response = HTTP.get(url, auth_headers(client); timeout=30.0)
    result = JSON.parse(String(response.body))
    
    get(result, "labels", Dict{String,Any}[])
end

"""
    modify_labels(client::GmailClient, message_id::String;
                  add_labels::Vector{String}=String[],
                  remove_labels::Vector{String}=String[]) -> EmailMessage
"""
function modify_labels(client::GmailClient, message_id::String;
                      add_labels::Vector{String}=String[],
                      remove_labels::Vector{String}=String[])::EmailMessage
    ensure_auth!(client)
    
    url = "https://gmail.googleapis.com/gmail/v1/users/me/messages/$(message_id)/modify"
    
    body = JSON.json(Dict(
        "addLabelIds" => add_labels,
        "removeLabelIds" => remove_labels
    ))
    
    response = HTTP.post(url, auth_headers(client), body; timeout=30.0)
    result = JSON.parse(String(response.body))
    
    parse_message(result)
end

"""
    archive_message(client::GmailClient, message_id::String)
"""
function archive_message(client::GmailClient, message_id::String)
    modify_labels(client, message_id; remove_labels=["INBOX"])
end

"""
    star_message(client::GmailClient, message_id::String)
"""
function star_message(client::GmailClient, message_id::String)
    modify_labels(client, message_id; add_labels=["STARRED"])
end

"""
    trash_message(client::GmailClient, message_id::String)
"""
function trash_message(client::GmailClient, message_id::String)
    modify_labels(client, message_id; add_labels=["TRASH"])
end

"""
    mark_read(client::GmailClient, message_id::String)
"""
function mark_read(client::GmailClient, message_id::String)
    modify_labels(client, message_id; remove_labels=["UNREAD"])
end

"""
    mark_unread(client::GmailClient, message_id::String)
"""
function mark_unread(client::GmailClient, message_id::String)
    modify_labels(client, message_id; add_labels=["UNREAD"])
end

# ============================================================================
# SEARCH AND QUERIES
# ============================================================================

"""
    build_search_query(;from::String="", to::String="", subject::String="",
                       has_words::Vector{String}=String[],
                       exclude_words::Vector{String}=String[],
                       has_attachment::Bool=false,
                       date_range::Union{Tuple{Date,Date},Nothing}=nothing) -> String

Build Gmail search query string.
"""
function build_search_query(;from::String="", to::String="", subject::String="",
                           has_words::Vector{String}=String[],
                           exclude_words::Vector{String}=String[],
                           has_attachment::Bool=false,
                           date_range::Union{Tuple{Date,Date},Nothing}=nothing)::String
    parts = String[]
    
    !isempty(from) && push!(parts, "from:$from")
    !isempty(to) && push!(parts, "to:$to")
    !isempty(subject) && push!(parts, "subject:$subject")
    
    for word in has_words
        push!(parts, word)
    end
    
    for word in exclude_words
        push!(parts, "-$word")
    end
    
    has_attachment && push!(parts, "has:attachment")
    
    if date_range !== nothing
        start_date, end_date = date_range
        push!(parts, "after:$(Dates.format(start_date, "yyyy/MM/dd"))")
        push!(parts, "before:$(Dates.format(end_date, "yyyy/MM/dd"))")
    end
    
    join(parts, " ")
end

"""
    search_emails(client::GmailClient, query::String; max_results::Int=50) -> Vector{EmailMessage}

Search emails and return full messages.
"""
function search_emails(client::GmailClient, query::String; max_results::Int=50)::Vector{EmailMessage}
    message_refs = list_messages(client; query=query, max_results=max_results)
    
    messages = EmailMessage[]
    for ref in message_refs
        try
            push!(messages, get_message(client, ref["id"]))
        catch e
            @warn "Failed to fetch message" id=ref["id"] error=e
        end
    end
    
    messages
end

# ============================================================================
# EMAIL SUMMARIZATION
# ============================================================================

"""
    summarize_email(client::GmailClient, message::EmailMessage;
                    llm_callback::Union{Function,Nothing}=nothing) -> Dict{String,Any}

Generate AI summary of email.
"""
function summarize_email(client::GmailClient, message::EmailMessage;
                        llm_callback::Union{Function,Nothing}=nothing)::Dict{String,Any}
    
    # Check cache
    if client.cache_db !== nothing
        result = SQLite.DBInterface.execute(client.cache_db, 
            "SELECT * FROM email_summaries WHERE message_id = ?", (message.id,))
        
        for row in result
            return Dict(
                "summary" => row.summary,
                "key_points" => JSON.parse(row.key_points),
                "action_items" => JSON.parse(row.action_items),
                "cached" => true
            )
        end
    end
    
    # Generate summary
    prompt = """
    Summarize this email concisely:
    
    From: $(message.from)
    Subject: $(message.subject)
    Date: $(message.date)
    
    Body:
    $(length(message.body_text) > 2000 ? message.body_text[1:2000] * "..." : message.body_text)
    
    Provide:
    1. One-sentence summary
    2. 2-3 key bullet points
    3. Any action items (tasks, deadlines, questions needing response)
    """
    
    summary = ""
    key_points = String[]
    action_items = String[]
    
    if llm_callback !== nothing
        try
            response = llm_callback(prompt)
            # Parse response (simplified)
            summary = response
            key_points = extract_bullets(response)
            action_items = extract_action_items(response)
        catch e
            @warn "LLM summarization failed" error=e
            summary = message.snippet
        end
    else
        summary = message.snippet
    end
    
    # Cache result
    if client.cache_db !== nothing
        try
            SQLite.execute(client.cache_db, """
                INSERT OR REPLACE INTO email_summaries 
                (message_id, summary, key_points, action_items, generated_at)
                VALUES (?, ?, ?, ?, ?)
            """, (message.id, summary, JSON.json(key_points), JSON.json(action_items), string(now())))
        catch e
            @warn "Failed to cache summary" error=e
        end
    end
    
    Dict(
        "summary" => summary,
        "key_points" => key_points,
        "action_items" => action_items,
        "cached" => false
    )
end

"""
    summarize_thread(client::GmailClient, thread::EmailThread;
                    llm_callback::Union{Function,Nothing}=nothing) -> Dict{String,Any}

Summarize email thread conversation.
"""
function summarize_thread(client::GmailClient, thread::EmailThread;
                         llm_callback::Union{Function,Nothing}=nothing)::Dict{String,Any}
    
    conversation = join([
        "$(msg.from.name === nothing ? msg.from.address : msg.from.name): $(msg.body_text[1:min(500, length(msg.body_text))])"
        for msg in thread.messages
    ], "\n\n---\n\n")
    
    prompt = """
    Summarize this email thread:
    
    Subject: $(thread.subject)
    Participants: $(join(collect(thread.participants), ", "))
    
    Conversation:
    $conversation
    
    Provide:
    1. Overall summary
    2. Current status/outcome
    3. Next steps or pending items
    4. Who needs to respond
    """
    
    if llm_callback !== nothing
        try
            response = llm_callback(prompt)
            return Dict(
                "summary" => response,
                "participants" => collect(thread.participants),
                "message_count" => length(thread.messages)
            )
        catch e
            @warn "Thread summarization failed" error=e
        end
    end
    
    Dict(
        "summary" => thread.snippet,
        "participants" => collect(thread.participants),
        "message_count" => length(thread.messages)
    )
end

function extract_bullets(text::String)::Vector{String}
    # Extract bullet points (lines starting with - or • or digits)
    bullets = String[]
    for line in split(text, '\n')
        m = match(r"^\s*(?:[-•*]|\d+[.)])\s+(.+)$", line)
        if m !== nothing
            push!(bullets, strip(m.captures[1]))
        end
    end
    bullets
end

function extract_action_items(text::String)::Vector{String}
    # Extract action items (simplified)
    items = String[]
    lines = split(text, '\n')
    
    in_action_section = false
    for line in lines
        if occursin(r"action\s*items?|todo|tasks?|deadline", lowercase(line))
            in_action_section = true
            continue
        end
        
        if in_action_section
            if isempty(strip(line))
                in_action_section = false
            else
                m = match(r"^\s*(?:[-•*]|\d+[.)])?\s*(.+)$", line)
                if m !== nothing
                    push!(items, strip(m.captures[1]))
                end
            end
        end
    end
    
    items
end

# ============================================================================
# BATCH OPERATIONS
# ============================================================================

"""
    batch_archive(client::GmailClient, message_ids::Vector{String})
"""
function batch_archive(client::GmailClient, message_ids::Vector{String})
    for id in message_ids
        try
            archive_message(client, id)
        catch e
            @warn "Failed to archive" id=id error=e
        end
    end
end

"""
    batch_label(client::GmailClient, message_ids::Vector{String},
                add::Vector{String}, remove::Vector{String})
"""
function batch_label(client::GmailClient, message_ids::Vector{String},
                    add::Vector{String}, remove::Vector{String})
    for id in message_ids
        try
            modify_labels(client, id; add_labels=add, remove_labels=remove)
        catch e
            @warn "Failed to modify labels" id=id error=e
        end
    end
end

"""
    batch_delete(client::GmailClient, message_ids::Vector{String})
"""
function batch_delete(client::GmailClient, message_ids::Vector{String})
    for id in message_ids
        try
            trash_message(client, id)
        catch e
            @warn "Failed to trash" id=id error=e
        end
    end
end

# ============================================================================
# SMTP CLIENT (Generic)
# ============================================================================

"""
    SMTPClient(config::EmailConfig) -> SMTPClient
"""
function SMTPClient(config::EmailConfig)::SMTPClient
    SMTPClient(config, false)
end

"""
    send_smtp_email(client::SMTPClient, to::Vector{EmailAddress},
                   subject::String, body_text::String, body_html::String="";
                   kwargs...) -> Bool

Send email via SMTP.
"""
function send_smtp_email(client::SMTPClient, to::Vector{EmailAddress},
                        subject::String, body_text::String, body_html::String="";
                        cc::Vector{EmailAddress}=EmailAddress[],
                        bcc::Vector{EmailAddress}=EmailAddress[],
                        attachments::Vector{EmailAttachment}=EmailAttachment[])::Bool
    
    isempty(client.config.smtp_host) && error("SMTP host not configured")
    
    # Build MIME message
    from = EmailAddress(client.config.smtp_from_email, client.config.smtp_from_name)
    msg = build_mime_message(to, subject, body_text, body_html;
                            cc=cc, bcc=bcc, from=from, attachments=attachments)
    
    # Use external SMTP command or library
    # This is a stub - real implementation would use SMTPClient.jl or similar
    
    temp_msg = tempname() * ".eml"
    write(temp_msg, msg)
    
    try
        if Sys.islinux()
            # Use sendmail or msmtp
            cmd = `msmtp --read-envelope-from --read-recipients $temp_msg`
            run(cmd)
        else
            # Fallback to curl SMTP
            # curl smtp://host:port --mail-from from --mail-rcpt to --upload-file msg
            for recipient in to
                cmd = `curl -s smtp://$(client.config.smtp_host):$(client.config.smtp_port) 
                       --mail-from $(client.config.smtp_from_email)
                       --mail-rcpt $(recipient.address)
                       --upload-file $temp_msg
                       --user $(client.config.smtp_username):$(client.config.smtp_password)`
                run(cmd)
            end
        end
        
        return true
    catch e
        @error "SMTP send failed" error=e
        return false
    finally
        rm(temp_msg; force=true)
    end
end

function randstring(n::Int)::String
    join([rand('a':'z') for _ in 1:n])
end

end # module EmailClient
