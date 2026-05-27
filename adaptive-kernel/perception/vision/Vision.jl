"""
Vision — Image understanding and visual perception for Itheris

Provides:
- Screenshot capture (desktop, window, region)
- Camera capture
- VLM integration (GPT-4V, Claude, local VLM)
- OCR for document understanding
- Image preprocessing and analysis
"""

module Vision

using HTTP
using JSON
using Base64
using Logging
using Dates
using UUIDs

export
    # Types
    VisionConfig, ImageCapture, VLMResult, OCRResult,
    # Configuration
    VLMProvider, OCRProvider,
    # Capture
    capture_screen, capture_window, capture_region, capture_camera,
    # VLM
    analyze_image, analyze_images, stream_visual_query,
    # OCR
    extract_text, extract_text_regions, extract_table,
    # Utilities
    preprocess_image, encode_image_base64, decode_image_base64,
    # Batch processing
    analyze_batch, compare_images

# ============================================================================
# CONFIGURATION
# ============================================================================

"""
    VLMProvider — Visual Language Model providers
"""
@enum VLMProvider begin
    gpt4_vision        # OpenAI GPT-4V
    claude_vision      # Anthropic Claude 3
    llava_local        # Local LLaVA
    qwen_local         # Local Qwen-VL
end

"""
    OCRProvider — OCR providers
"""
@enum OCRProvider begin
    tesseract_local    # Local Tesseract
    easyocr_local      # Local EasyOCR
    azure_vision       # Azure Computer Vision
    google_vision      # Google Cloud Vision
end

"""
    VisionConfig — Configuration for vision capabilities
"""
mutable struct VisionConfig
    # VLM Settings
    vlm_provider::VLMProvider
    vlm_api_key::String
    vlm_model::String
    vlm_max_tokens::Int
    vlm_temperature::Float64
    
    # OCR Settings
    ocr_provider::OCRProvider
    ocr_api_key::String
    ocr_language::String
    
    # Capture Settings
    screenshot_format::String
    screenshot_quality::Int
    camera_device::Int
    camera_resolution::Tuple{Int,Int}
    
    # Paths
    cache_dir::String
    temp_dir::String
end

"""
    default_vision_config() -> VisionConfig

Create default vision configuration from environment.
"""
function default_vision_config()::VisionConfig
    vlm_provider_str = get(ENV, "VLM_PROVIDER", "gpt4")
    vlm_provider = if vlm_provider_str == "claude"
        claude_vision
    elseif vlm_provider_str == "llava"
        llava_local
    elseif vlm_provider_str == "qwen"
        qwen_local
    else
        gpt4_vision
    end
    
    ocr_provider_str = get(ENV, "OCR_PROVIDER", "tesseract")
    ocr_provider = if ocr_provider_str == "easyocr"
        easyocr_local
    elseif ocr_provider_str == "azure"
        azure_vision
    elseif ocr_provider_str == "google"
        google_vision
    else
        tesseract_local
    end
    
    VisionConfig(
        vlm_provider,
        get(ENV, "OPENAI_API_KEY", get(ENV, "ANTHROPIC_API_KEY", "")),
        get(ENV, "VLM_MODEL", "gpt-4-vision-preview"),
        4096,
        0.7,
        
        ocr_provider,
        get(ENV, "OCR_API_KEY", ""),
        get(ENV, "OCR_LANG", "eng"),
        
        "png",
        95,
        0,
        (1920, 1080),
        
        joinpath(@__DIR__, "..", "..", "cache", "vision"),
        joinpath(@__DIR__, "..", "..", "temp")
    )
end

# ============================================================================
# DATA STRUCTURES
# ============================================================================

"""
    ImageCapture — Captured image data
"""
struct ImageCapture
    id::UUID
    data::Vector{UInt8}
    format::String
    width::Int
    height::Int
    timestamp::DateTime
    source::String  # "screen", "window", "camera", "file"
    metadata::Dict{String,Any}
end

"""
    VLMResult — Visual language model analysis result
"""
struct VLMResult
    description::String
    objects::Vector{Dict{String,Any}}
    text_detected::Vector{String}
    confidence::Float64
    raw_response::Dict{String,Any}
    processing_time_ms::Float64
    tokens_used::Int
end

"""
    OCRResult — OCR extraction result
"""
struct OCRResult
    full_text::String
    text_regions::Vector{Dict{String,Any}}
    confidence::Float64
    language::String
    processing_time_ms::Float64
end

"""
    TextRegion — Detected text region with bounding box
"""
struct TextRegion
    text::String
    x::Int
    y::Int
    width::Int
    height::Int
    confidence::Float64
end

# ============================================================================
# SCREEN CAPTURE
# ============================================================================

"""
    capture_screen(;region::Union{Nothing,Tuple{Int,Int,Int,Int}}=nothing,
                   monitor::Int=0) -> ImageCapture

Capture full screen or specific region.
Region format: (x, y, width, height)
"""
function capture_screen(;region::Union{Nothing,Tuple{Int,Int,Int,Int}}=nothing,
                       monitor::Int=0)::ImageCapture
    # Use platform-specific screen capture
    temp_path = tempname() * ".png"
    
    try
        if Sys.islinux()
            if region !== nothing
                x, y, w, h = region
                run(`import -window root -crop $(w)x$(h)+$(x)+$(y) $temp_path`)
            else
                # Get screen dimensions and capture
                run(`import -window root $temp_path`)
            end
        elseif Sys.isapple()
            if region !== nothing
                x, y, w, h = region
                # macOS screenshot with region
                run(`screencapture -R$(x),$(y),$(w),$(h) $temp_path`)
            else
                run(`screencapture $temp_path`)
            end
        elseif Sys.iswindows()
            # Use PowerShell for Windows screenshot
            ps_cmd = """
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            \$screen = [System.Windows.Forms.Screen]::AllScreens[$monitor]
            \$bounds = if ($(region !== nothing)) { 
                [System.Drawing.Rectangle]::FromLTRB($(region[1]), $(region[2]), 
                    $(region[1] + region[3]), $(region[2] + region[4]))
            } else { 
                \$screen.Bounds 
            }
            \$bitmap = New-Object System.Drawing.Bitmap(\$bounds.Width, \$bounds.Height)
            \$graphics = [System.Drawing.Graphics]::FromImage(\$bitmap)
            \$graphics.CopyFromScreen(\$bounds.Location, [System.Drawing.Point]::Empty, \$bounds.Size)
            \$bitmap.Save('$temp_path')
            \$graphics.Dispose()
            \$bitmap.Dispose()
            """
            run(`powershell -Command $ps_cmd`)
        end
        
        data = read(temp_path)
        # Get image dimensions (simplified - would use proper image library)
        width, height = get_image_dimensions(temp_path)
        
        return ImageCapture(
            uuid4(),
            data,
            "png",
            width,
            height,
            now(),
            "screen",
            Dict("monitor" => monitor, "region" => region)
        )
        
    catch e
        @error "Screen capture failed" error=e
        rethrow(e)
    finally
        rm(temp_path; force=true)
    end
end

"""
    capture_window(window_title::String) -> ImageCapture

Capture specific window by title.
"""
function capture_window(window_title::String)::ImageCapture
    temp_path = tempname() * ".png"
    
    try
        if Sys.islinux()
            # Use xdotool and import
            window_id = readchomp(`xdotool search --name $window_title`)
            run(`import -window $window_id $temp_path`)
        elseif Sys.isapple()
            # Use screencapture with window ID (requires applescript)
            error("Window capture on macOS requires AppleScript implementation")
        elseif Sys.iswindows()
            ps_cmd = """
            Add-Type @"
            using System;
            using System.Runtime.InteropServices;
            public class WinAPI {
                [DllImport("user32.dll")]
                public static extern IntPtr FindWindow(null, string title);
                [DllImport("user32.dll")]
                public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
                public struct RECT { public int Left, Top, Right, Bottom; }
            }
            "@
            \$hwnd = [WinAPI]::FindWindow(\$null, '$window_title')
            if (\$hwnd -eq 0) { throw 'Window not found' }
            \$rect = New-Object WinAPI+RECT
            [WinAPI]::GetWindowRect(\$hwnd, [ref]\$rect)
            \$bounds = [System.Drawing.Rectangle]::FromLTRB(\$rect.Left, \$rect.Top, \$rect.Right, \$rect.Bottom)
            \$bitmap = New-Object System.Drawing.Bitmap(\$bounds.Width, \$bounds.Height)
            \$graphics = [System.Drawing.Graphics]::FromImage(\$bitmap)
            \$graphics.CopyFromScreen(\$bounds.Location, [System.Drawing.Point]::Empty, \$bounds.Size)
            \$bitmap.Save('$temp_path')
            """
            run(`powershell -Command $ps_cmd`)
        end
        
        data = read(temp_path)
        width, height = get_image_dimensions(temp_path)
        
        return ImageCapture(
            uuid4(),
            data,
            "png",
            width,
            height,
            now(),
            "window",
            Dict("window_title" => window_title)
        )
        
    catch e
        @error "Window capture failed" error=e
        rethrow(e)
    finally
        rm(temp_path; force=true)
    end
end

"""
    capture_region(x::Int, y::Int, width::Int, height::Int) -> ImageCapture

Capture specific screen region.
"""
function capture_region(x::Int, y::Int, width::Int, height::Int)::ImageCapture
    capture_screen(region=(x, y, width, height))
end

"""
    capture_camera(;device::Int=0, resolution::Tuple{Int,Int}=(1920,1080),
                   duration_seconds::Float64=0.0) -> ImageCapture

Capture from camera. If duration > 0, captures video frame.
"""
function capture_camera(;device::Int=0, resolution::Tuple{Int,Int}=(1920,1080),
                       duration_seconds::Float64=0.0)::ImageCapture
    temp_path = tempname() * ".jpg"
    
    try
        w, h = resolution
        
        if Sys.islinux()
            # Try fswebcam first, then ffmpeg
            if duration_seconds > 0
                # Capture frame from video
                run(`ffmpeg -f v4l2 -i /dev/video$(device) -vframes 1 -s $(w)x$(h) $temp_path`)
            else
                run(`fswebcam -d /dev/video$(device) -r $(w)x$(h) --no-banner $temp_path`)
            end
        elseif Sys.isapple()
            # Use AVFoundation through ffmpeg
            run(`ffmpeg -f avfoundation -i "$(device)" -vframes 1 -s $(w)x$(h) $temp_path`)
        elseif Sys.iswindows()
            # Use DirectShow through ffmpeg
            run(`ffmpeg -f dshow -i video="$(device)" -vframes 1 -s $(w)x$(h) $temp_path`)
        end
        
        data = read(temp_path)
        
        return ImageCapture(
            uuid4(),
            data,
            "jpg",
            w,
            h,
            now(),
            "camera",
            Dict("device" => device, "duration" => duration_seconds)
        )
        
    catch e
        @error "Camera capture failed" error=e
        # Return a placeholder/empty capture on failure
        return ImageCapture(
            uuid4(),
            UInt8[],
            "jpg",
            0,
            0,
            now(),
            "camera",
            Dict("error" => string(e))
        )
    finally
        rm(temp_path; force=true)
    end
end

# ============================================================================
# VLM - VISUAL LANGUAGE MODEL
# ============================================================================

"""
    analyze_image(config::VisionConfig, image::ImageCapture, 
                  prompt::String="What's in this image?") -> VLMResult

Analyze image using configured VLM.
"""
function analyze_image(config::VisionConfig, image::ImageCapture,
                      prompt::String="What's in this image?")::VLMResult
    if config.vlm_provider == gpt4_vision
        return analyze_gpt4v(config, image, prompt)
    elseif config.vlm_provider == claude_vision
        return analyze_claude(config, image, prompt)
    else
        return analyze_local_vlm(config, image, prompt)
    end
end

"""
    analyze_images(config::VisionConfig, images::Vector{ImageCapture},
                   prompt::String="Compare these images.") -> VLMResult

Analyze multiple images.
"""
function analyze_images(config::VisionConfig, images::Vector{ImageCapture},
                       prompt::String="Compare these images.")::VLMResult
    if config.vlm_provider == gpt4_vision
        return analyze_gpt4v_multi(config, images, prompt)
    else
        # Fallback to analyzing first image
        analyze_image(config, images[1], prompt)
    end
end

"""
    analyze_gpt4v(config::VisionConfig, image::ImageCapture, prompt::String) -> VLMResult
"""
function analyze_gpt4v(config::VisionConfig, image::ImageCapture, prompt::String)::VLMResult
    # SECURITY: Gate external API calls behind environment variable
    vision_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_VISION", "0")) in ["1", "true", "yes"]
    isempty(config.vlm_api_key) && (vision_enabled = false)
    
    if !vision_enabled
        @info "Vision disabled - returning empty result"
        return VLMResult("", String[], String[], 0.0, Dict(), 0.0, 0)
    end

    url = "https://api.openai.com/v1/chat/completions"

    headers = [
        "Authorization" => "Bearer $(config.vlm_api_key)",
        "Content-Type" => "application/json"
    ]

    base64_image = encode_image_base64(image.data)
    
    body = JSON.json(Dict(
        "model" => config.vlm_model,
        "messages" => [
            Dict(
                "role" => "user",
                "content" => [
                    Dict("type" => "text", "text" => prompt),
                    Dict(
                        "type" => "image_url",
                        "image_url" => Dict(
                            "url" => "data:image/$(image.format);base64,$(base64_image)"
                        )
                    )
                ]
            )
        ],
        "max_tokens" => config.vlm_max_tokens,
        "temperature" => config.vlm_temperature
    ))
    
    start_time = time()
    
    try
        response = HTTP.post(url, headers, body; timeout=60.0)
        result = JSON.parse(String(response.body))
        
        processing_time = (time() - start_time) * 1000
        
        content = get(result, "choices", [Dict()])[1]
        message = get(content, "message", Dict())
        text = get(message, "content", "")
        
        usage = get(result, "usage", Dict())
        
        return VLMResult(
            text,
            extract_objects(text),
            extract_text_mentions(text),
            0.9,  # GPT-4V generally high confidence
            result,
            processing_time,
            get(usage, "total_tokens", 0)
        )
        
    catch e
        @error "GPT-4V analysis failed" error=e
        # Return empty result instead of rethrowing (security policy)
        return VLMResult("", String[], String[], 0.0, Dict(), 0.0, 0)
    end
end

"""
    analyze_gpt4v_multi(config::VisionConfig, images::Vector{ImageCapture}, prompt::String) -> VLMResult
"""
function analyze_gpt4v_multi(config::VisionConfig, images::Vector{ImageCapture}, prompt::String)::VLMResult
    # SECURITY: Gate external API calls behind environment variable
    vision_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_VISION", "0")) in ["1", "true", "yes"]
    isempty(config.vlm_api_key) && (vision_enabled = false)
    
    if !vision_enabled
        @info "Vision disabled - returning empty result"
        return VLMResult("", String[], String[], 0.0, Dict(), 0.0, 0)
    end

    url = "https://api.openai.com/v1/chat/completions"
    headers = [
        "Authorization" => "Bearer $(config.vlm_api_key)",
        "Content-Type" => "application/json"
    ]
    
    # Build content array with text and all images
    content = Dict{String,Any}[Dict("type" => "text", "text" => prompt)]
    
    for image in images
        base64_image = encode_image_base64(image.data)
        push!(content, Dict(
            "type" => "image_url",
            "image_url" => Dict(
                "url" => "data:image/$(image.format);base64,$(base64_image)"
            )
        ))
    end
    
    body = JSON.json(Dict(
        "model" => config.vlm_model,
        "messages" => [Dict("role" => "user", "content" => content)],
        "max_tokens" => config.vlm_max_tokens,
        "temperature" => config.vlm_temperature
    ))
    
    start_time = time()
    
    try
        response = HTTP.post(url, headers, body; timeout=90.0)
        result = JSON.parse(String(response.body))
        
        processing_time = (time() - start_time) * 1000
        
        content = get(result, "choices", [Dict()])[1]
        message = get(content, "message", Dict())
        text = get(message, "content", "")
        
        usage = get(result, "usage", Dict())
        
        return VLMResult(
            text,
            extract_objects(text),
            extract_text_mentions(text),
            0.9,
            result,
            processing_time,
            get(usage, "total_tokens", 0)
        )
        
    catch e
        @error "GPT-4V multi-image analysis failed" error=e
        # Return empty result instead of rethrowing (security policy)
        return VLMResult("", String[], String[], 0.0, Dict(), 0.0, 0)
    end
end

"""
    analyze_claude(config::VisionConfig, image::ImageCapture, prompt::String) -> VLMResult
"""
function analyze_claude(config::VisionConfig, image::ImageCapture, prompt::String)::VLMResult
    # SECURITY: Gate external API calls behind environment variable
    vision_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_VISION", "0")) in ["1", "true", "yes"]
    isempty(config.vlm_api_key) && (vision_enabled = false)

    if !vision_enabled
        @info "Claude vision disabled - returning empty result"
        return VLMResult("", String[], String[], 0.0, Dict(), 0.0, 0)
    end

    url = "https://api.anthropic.com/v1/messages"
    
    headers = [
        "x-api-key" => config.vlm_api_key,
        "Content-Type" => "application/json",
        "anthropic-version" => "2023-06-01"
    ]
    
    base64_image = encode_image_base64(image.data)
    media_type = image.format == "png" ? "image/png" : "image/jpeg"
    
    body = JSON.json(Dict(
        "model" => "claude-3-opus-20240229",
        "max_tokens" => config.vlm_max_tokens,
        "messages" => [
            Dict(
                "role" => "user",
                "content" => [
                    Dict(
                        "type" => "image",
                        "source" => Dict(
                            "type" => "base64",
                            "media_type" => media_type,
                            "data" => base64_image
                        )
                    ),
                    Dict("type" => "text", "text" => prompt)
                ]
            )
        ]
    ))
    
    start_time = time()
    
    try
        response = HTTP.post(url, headers, body; timeout=60.0)
        result = JSON.parse(String(response.body))
        
        processing_time = (time() - start_time) * 1000
        
        content = get(result, "content", [Dict()])[1]
        text = get(content, "text", "")
        
        usage = get(result, "usage", Dict())
        
        return VLMResult(
            text,
            extract_objects(text),
            extract_text_mentions(text),
            0.9,
            result,
            processing_time,
            get(usage, "input_tokens", 0) + get(usage, "output_tokens", 0)
        )
        
    catch e
        @error "Claude vision analysis failed" error=e
        # Return empty result instead of rethrowing (security policy)
        return VLMResult("", String[], String[], 0.0, Dict("error" => string(e)), 0.0, 0)
    end
end

"""
    analyze_local_vlm(config::VisionConfig, image::ImageCapture, prompt::String) -> VLMResult

Analyze using local VLM (LLaVA, Qwen-VL via Python).
"""
function analyze_local_vlm(config::VisionConfig, image::ImageCapture, prompt::String)::VLMResult
    temp_path = joinpath(config.temp_dir, "vlm_input_$(randstring(8)).$(image.format)")
    mkpath(dirname(temp_path))
    
    try
        write(temp_path, image.data)
        
        if config.vlm_provider == llava_local
            # Call LLaVA via Python
            cmd = `python3 -m llava.serve.cli --model-path liuhaotian/llava-v1.5-7b 
                   --image-file $temp_path --query "$prompt"`
            output = read(cmd, String)
            
            return VLMResult(
                output,
                extract_objects(output),
                extract_text_mentions(output),
                0.7,
                Dict("raw" => output),
                0.0,
                0
            )
        else
            # Qwen-VL
            cmd = `python3 -c "
import torch
from transformers import AutoTokenizer, AutoModelForCausalLM
from PIL import Image

model = AutoModelForCausalLM.from_pretrained('Qwen/Qwen-VL', trust_remote_code=True)
tokenizer = AutoTokenizer.from_pretrained('Qwen/Qwen-VL', trust_remote_code=True)

query = tokenizer.from_list_format([
    {'image': '$temp_path'},
    {'text': '$prompt'},
])
response, _ = model.chat(tokenizer, query=query, history=None)
print(response)
"`
            output = read(cmd, String)
            
            return VLMResult(
                output,
                extract_objects(output),
                extract_text_mentions(output),
                0.7,
                Dict("raw" => output),
                0.0,
                0
            )
        end
        
    catch e
        @error "Local VLM analysis failed" error=e
        # SECURITY: Return empty result instead of falling back to GPT-4V
        @warn "VLM failed - returning empty result per local-only policy"
        return VLMResult("", String[], String[], 0.0, Dict("error" => string(e)), 0.0, 0)
    finally
        rm(temp_path; force=true)
    end
end

# ============================================================================
# OCR - OPTICAL CHARACTER RECOGNITION
# ============================================================================

"""
    extract_text(config::VisionConfig, image::ImageCapture) -> OCRResult

Extract all text from image.
"""
function extract_text(config::VisionConfig, image::ImageCapture)::OCRResult
    if config.ocr_provider == tesseract_local
        return ocr_tesseract(config, image)
    elseif config.ocr_provider == easyocr_local
        return ocr_easyocr(config, image)
    elseif config.ocr_provider == azure_vision
        return ocr_azure(config, image)
    else
        return ocr_google(config, image)
    end
end

"""
    extract_text_regions(config::VisionConfig, image::ImageCapture) -> Vector{TextRegion}

Extract text with bounding boxes.
"""
function extract_text_regions(config::VisionConfig, image::ImageCapture)::Vector{TextRegion}
    ocr_result = extract_text(config, image)
    
    regions = TextRegion[]
    for region in ocr_result.text_regions
        push!(regions, TextRegion(
            get(region, "text", ""),
            get(region, "x", 0),
            get(region, "y", 0),
            get(region, "width", 0),
            get(region, "height", 0),
            get(region, "confidence", 0.0)
        ))
    end
    
    regions
end

"""
    extract_table(config::VisionConfig, image::ImageCapture) -> Vector{Vector{String}}

Extract table structure from image.
"""
function extract_table(config::VisionConfig, image::ImageCapture)::Vector{Vector{String}}
    # First do OCR to get text with positions
    regions = extract_text_regions(config, image)
    
    # Simple table detection by grouping text into rows/columns
    # Sort by Y position to group rows
    sorted_by_y = sort(regions, by=r -> r.y)
    
    # Cluster into rows using Y position similarity
    row_threshold = 20  # pixels
    rows = Vector{TextRegion}[]
    current_row = TextRegion[]
    
    for region in sorted_by_y
        if isempty(current_row) || abs(region.y - current_row[end].y) < row_threshold
            push!(current_row, region)
        else
            push!(rows, current_row)
            current_row = [region]
        end
    end
    
    !isempty(current_row) && push!(rows, current_row)
    
    # Sort each row by X position
    table_data = Vector{String}[]
    for row in rows
        sorted_row = sort(row, by=r -> r.x)
        push!(table_data, [r.text for r in sorted_row])
    end
    
    table_data
end

"""
    ocr_tesseract(config::VisionConfig, image::ImageCapture) -> OCRResult
"""
function ocr_tesseract(config::VisionConfig, image::ImageCapture)::OCRResult
    temp_path = joinpath(config.temp_dir, "ocr_tesseract_$(randstring(8)).$(image.format)")
    output_path = temp_path * ".txt"
    
    try
        write(temp_path, image.data)
        
        # Run tesseract
        run(`tesseract $temp_path $(temp_path) -l $(config.ocr_language)`)
        
        text = isfile(output_path) ? read(output_path, String) : ""
        
        # Also try to get bounding boxes
        hocr_path = temp_path * ".hocr"
        regions = Dict{String,Any}[]
        
        if isfile(hocr_path)
            hocr_content = read(hocr_path, String)
            regions = parse_hocr(hocr_content)
        end
        
        return OCRResult(
            text,
            regions,
            0.8,  # Tesseract generally reliable
            config.ocr_language,
            0.0
        )
        
    catch e
        @error "Tesseract OCR failed" error=e
        return OCRResult("", Dict{String,Any}[], 0.0, config.ocr_language, 0.0)
    finally
        rm(temp_path; force=true)
        rm(output_path; force=true)
        rm(temp_path * ".hocr"; force=true)
    end
end

"""
    ocr_easyocr(config::VisionConfig, image::ImageCapture) -> OCRResult
"""
function ocr_easyocr(config::VisionConfig, image::ImageCapture)::OCRResult
    temp_path = joinpath(config.temp_dir, "ocr_easyocr_$(randstring(8)).$(image.format)")
    
    try
        write(temp_path, image.data)
        
        # Call EasyOCR via Python
        cmd = `python3 -c "
import easyocr
import json

reader = easyocr.Reader(['$(config.ocr_language)'])
results = reader.readtext('$temp_path')

output = []
for (bbox, text, conf) in results:
    x_coords = [p[0] for p in bbox]
    y_coords = [p[1] for p in bbox]
    output.append({
        'text': text,
        'x': int(min(x_coords)),
        'y': int(min(y_coords)),
        'width': int(max(x_coords) - min(x_coords)),
        'height': int(max(y_coords) - min(y_coords)),
        'confidence': float(conf)
    })

print(json.dumps(output))
"`
        
        output = read(cmd, String)
        regions = JSON.parse(output)
        
        full_text = join([r["text"] for r in regions], " ")
        avg_conf = isempty(regions) ? 0.0 : mean([r["confidence"] for r in regions])
        
        return OCRResult(
            full_text,
            regions,
            avg_conf,
            config.ocr_language,
            0.0
        )
        
    catch e
        @error "EasyOCR failed" error=e
        # Fallback to tesseract
        return ocr_tesseract(config, image)
    finally
        rm(temp_path; force=true)
    end
end

"""
    ocr_azure(config::VisionConfig, image::ImageCapture) -> OCRResult
"""
function ocr_azure(config::VisionConfig, image::ImageCapture)::OCRResult
    # SECURITY: Gate external API calls behind environment variable
    ocr_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_OCR", "0")) in ["1", "true", "yes"]
    isempty(config.ocr_api_key) && (ocr_enabled = false)

    if !ocr_enabled
        @info "Azure OCR disabled - returning empty result"
        return OCRResult("", Dict{String,Any}[], 0.0, config.ocr_language, 0.0)
    end

    endpoint = get(ENV, "AZURE_VISION_ENDPOINT", "")
    isempty(endpoint) && error("AZURE_VISION_ENDPOINT not set")
    
    url = "$endpoint/vision/v3.2/ocr"
    headers = [
        "Ocp-Apim-Subscription-Key" => config.ocr_api_key,
        "Content-Type" => "application/octet-stream"
    ]
    
    try
        response = HTTP.post(url, headers, image.data; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        regions = Dict{String,Any}[]
        full_text_parts = String[]
        
        for region in get(result, "regions", [])
            for line in get(region, "lines", [])
                line_text = join([get(w, "text", "") for w in get(line, "words", [])], " ")
                push!(full_text_parts, line_text)
                
                bbox = parse.(Int, split(get(line, "boundingBox", "0,0,0,0"), ","))
                if length(bbox) >= 4
                    push!(regions, Dict(
                        "text" => line_text,
                        "x" => bbox[1],
                        "y" => bbox[2],
                        "width" => bbox[3],
                        "height" => bbox[4],
                        "confidence" => 0.9
                    ))
                end
            end
        end
        
        return OCRResult(
            join(full_text_parts, "\n"),
            regions,
            0.9,
            config.ocr_language,
            0.0
        )
        
    catch e
        @error "Azure OCR failed" error=e
        # Return empty result instead of rethrowing (security policy)
        return OCRResult("", Dict{String,Any}[], 0.0, config.ocr_language, 0.0)
    end
end

"""
    ocr_google(config::VisionConfig, image::ImageCapture) -> OCRResult
"""
function ocr_google(config::VisionConfig, image::ImageCapture)::OCRResult
    # SECURITY: Gate external API calls behind environment variable
    ocr_enabled = lowercase(get(ENV, "ITHERIS_ENABLE_OCR", "0")) in ["1", "true", "yes"]
    isempty(config.ocr_api_key) && (ocr_enabled = false)

    if !ocr_enabled
        @info "Google OCR disabled - returning empty result"
        return OCRResult("", Dict{String,Any}[], 0.0, config.ocr_language, 0.0)
    end

    url = "https://vision.googleapis.com/v1/images:annotate?key=$(config.ocr_api_key)"
    
    base64_image = encode_image_base64(image.data)
    
    body = JSON.json(Dict(
        "requests" => [
            Dict(
                "image" => Dict("content" => base64_image),
                "features" => [Dict("type" => "TEXT_DETECTION")]
            )
        ]
    ))
    
    try
        response = HTTP.post(url, ["Content-Type" => "application/json"], body; timeout=30.0)
        result = JSON.parse(String(response.body))
        
        annotation = get(result, "responses", [Dict()])[1]
        full_annotation = get(annotation, "fullTextAnnotation", Dict())
        text = get(full_annotation, "text", "")
        
        regions = Dict{String,Any}[]
        for page in get(full_annotation, "pages", [])
            for block in get(page, "blocks", [])
                for para in get(block, "paragraphs", [])
                    para_text = ""
                    for word in get(para, "words", [])
                        para_text *= join([get(s, "text", "") for s in get(word, "symbols", [])])
                    end
                    
                    verts = get(get(para, "boundingBox", Dict()), "vertices", [])
                    if length(verts) >= 2
                        x = verts[1]["x"]
                        y = verts[1]["y"]
                        width = verts[3]["x"] - x
                        height = verts[3]["y"] - y
                        conf = get(block, "confidence", 0.9)
                        
                        push!(regions, Dict(
                            "text" => para_text,
                            "x" => x,
                            "y" => y,
                            "width" => width,
                            "height" => height,
                            "confidence" => conf
                        ))
                    end
                end
            end
        end
        
        return OCRResult(text, regions, 0.9, config.ocr_language, 0.0)
        
    catch e
        @error "Google OCR failed" error=e
        # Return empty result instead of rethrowing (security policy)
        return OCRResult("", Dict{String,Any}[], 0.0, config.ocr_language, 0.0)
    end
end

# ============================================================================
# STREAMING AND BATCH
# ============================================================================

"""
    stream_visual_query(config::VisionConfig, image_source, prompt_callback)

Stream visual queries from a continuous image source.
"""
function stream_visual_query(config::VisionConfig, image_source, prompt_callback)
    # This would integrate with a video stream or camera feed
    # For now, a simple polling implementation
    
    while true
        image = image_source()
        prompt = prompt_callback()
        
        result = analyze_image(config, image, prompt)
        
        yield(result)
        
        sleep(1.0)  # Poll every second
    end
end

"""
    analyze_batch(config::VisionConfig, images::Vector{ImageCapture}, 
                  prompt::String) -> Vector{VLMResult}

Analyze batch of images efficiently.
"""
function analyze_batch(config::VisionConfig, images::Vector{ImageCapture},
                      prompt::String)::Vector{VLMResult}
    # Process in parallel where possible
    results = VLMResult[]
    
    # For API-based VLMs, batch where supported
    if config.vlm_provider in [gpt4_vision, claude_vision]
        # These APIs support multi-image in one request
        result = analyze_images(config, images, prompt)
        # Split result per image (heuristic)
        for i in 1:length(images)
            push!(results, VLMResult(
                result.description * " [Image $i]",
                result.objects,
                result.text_detected,
                result.confidence,
                result.raw_response,
                result.processing_time_ms / length(images),
                div(result.tokens_used, length(images))
            ))
        end
    else
        # Process sequentially for local VLMs
        for image in images
            push!(results, analyze_image(config, image, prompt))
        end
    end
    
    results
end

"""
    compare_images(config::VisionConfig, image1::ImageCapture, 
                   image2::ImageCapture) -> Dict{String,Any}

Compare two images and return differences.
"""
function compare_images(config::VisionConfig, image1::ImageCapture,
                       image2::ImageCapture)::Dict{String,Any}
    prompt = "Compare these two images. What are the main differences?"
    result = analyze_images(config, [image1, image2], prompt)
    
    Dict(
        "analysis" => result.description,
        "confidence" => result.confidence,
        "detected_changes" => result.objects,
        "processing_time_ms" => result.processing_time_ms
    )
end

# ============================================================================
# UTILITIES
# ============================================================================

"""
    preprocess_image(image::ImageCapture; operations::Vector{Symbol}=[:resize]) -> ImageCapture

Apply preprocessing operations to image.
"""
function preprocess_image(image::ImageCapture; operations::Vector{Symbol}=[:resize])::ImageCapture
    # This is a stub - real implementation would use ImageMagick or similar
    # Operations: :resize, :grayscale, :contrast, :denoise, :deskew
    
    temp_path = tempname() * ".$(image.format)"
    write(temp_path, image.data)
    
    try
        for op in operations
            if op == :resize && (image.width > 2048 || image.height > 2048)
                # Resize to fit within 2048x2048
                scale = min(2048 / image.width, 2048 / image.height)
                new_w = Int(image.width * scale)
                new_h = Int(image.height * scale)
                run(`convert $temp_path -resize $(new_w)x$(new_h) $temp_path`)
            elseif op == :grayscale
                run(`convert $temp_path -colorspace Gray $temp_path`)
            elseif op == :contrast
                run(`convert $temp_path -contrast-stretch 0x5% $temp_path`)
            end
        end
        
        new_data = read(temp_path)
        width, height = get_image_dimensions(temp_path)
        
        return ImageCapture(
            image.id,
            new_data,
            image.format,
            width,
            height,
            image.timestamp,
            image.source * "_preprocessed",
            merge(image.metadata, Dict("preprocessed" => true, "operations" => operations))
        )
        
    finally
        rm(temp_path; force=true)
    end
end

"""
    encode_image_base64(data::Vector{UInt8}) -> String
"""
function encode_image_base64(data::Vector{UInt8})::String
    Base64.base64encode(data)
end

"""
    decode_image_base64(str::String) -> Vector{UInt8}
"""
function decode_image_base64(str::String)::Vector{UInt8}
    Base64.base64decode(str)
end

# Helper functions
function get_image_dimensions(path::String)::Tuple{Int,Int}
    # Simplified - real implementation would use ImageMagick or similar
    try
        # Try to get dimensions using identify (ImageMagick)
        output = readchomp(`identify -format "%w %h" $path`)
        parts = split(output)
        return parse(Int, parts[1]), parse(Int, parts[2])
    catch
        # Fallback
        return 1920, 1080
    end
end

function extract_objects(text::String)::Vector{Dict{String,Any}}
    # Simple heuristic extraction
    # Real implementation would use proper NLP
    objects = Dict{String,Any}[]
    
    # Look for patterns like "a [object]" or "an [object]"
    for m in eachmatch(r"(?:a|an|the)\s+(\w+)", lowercase(text))
        push!(objects, Dict("name" => m.captures[1], "type" => "generic"))
    end
    
    objects
end

function extract_text_mentions(text::String)::Vector{String}
    # Extract quoted text or text that looks like OCR content
    mentions = String[]
    for m in eachmatch(r""""([^"]+)""", text)
        push!(mentions, m.captures[1])
    end
    mentions
end

function parse_hocr(hocr_content::String)::Vector{Dict{String,Any}}
    # Parse HOCR output from Tesseract
    # Simplified - real implementation would use XML parsing
    regions = Dict{String,Any}[]
    
    # Basic regex extraction
    pattern = raw"ocrx_word[^>]*title=\"bbox (\d+) (\d+) (\d+) (\d+)[^\"]*\"[^>]*>([^<]+)</span>"
    for m in eachmatch(Regex(pattern), hocr_content)
        if length(m.captures) >= 5
            push!(regions, Dict(
                "text" => m.captures[5],
                "x" => parse(Int, m.captures[1]),
                "y" => parse(Int, m.captures[2]),
                "width" => parse(Int, m.captures[3]) - parse(Int, m.captures[1]),
                "height" => parse(Int, m.captures[4]) - parse(Int, m.captures[2]),
                "confidence" => 0.8
            ))
        end
    end
    
    regions
end

function randstring(n::Int)::String
    join([rand('a':'z') for _ in 1:n])
end

# Required imports
mean(v; init=0.0) = isempty(v) ? init : sum(v) / length(v)

end # module Vision
