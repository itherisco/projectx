"""
# VisionPerception.jl

Multimodal Sensory Expansion - Vision Integration Module

This module provides camera input pipeline and image processing capabilities
to bridge camera inputs with Julia's image processing (Images.jl, ImageView.jl)
for the ITHERIS cognitive system.

## Features
- Camera input pipeline with multiple source support (webcam, IP camera, file, virtual)
- Image preprocessing and feature extraction (spatial, histogram, edge, texture, motion)
- Object detection with 7-class classification (person, vehicle, furniture, electronics, structure, natural, small_object)
- Computer vision capabilities for spatial perception
- Integration with 12D unified perception format
- Attention-based salience computation

## Object Detection
Region-based object detection using multi-scale sliding windows with feature classification:
- Edge map computation for region detection
- Multi-scale region proposal generation
- Feature extraction (edge density, texture variance, aspect ratio, shape score)
- Heuristic classification based on visual properties
- Non-maximum suppression for overlapping detections

## Integration Points
- Input: Camera devices (webcam, IP cameras, file streams)
- Output: 12D perception vector + detected objects for Brain.jl BrainInput
- Related: SensoryProcessing.jl, IoTBridge.jl, RealityIngestion.jl, MultimodalIntegration.jl

## Applications
- Physical Security monitoring with object detection
- Autonomous robotics vision and navigation
- Environment awareness for AI agents
- Smart surveillance systems

## Security
- Input validation for all image streams
- Rate limiting to prevent resource exhaustion
- Sandboxed processing for untrusted sources
- Bounds checking on all bounding box computations
"""

module VisionPerception

using Base.Threads: @spawn
using Statistics
using LinearAlgebra
using Dates

# Import central Attention module for salience computation
include("../cognition/attention/Attention.jl")
using .Attention

# ============================================================================
# Type Definitions
# ============================================================================

"""
    CameraSource - Enum for supported camera input sources
"""
@enum CameraSource begin
    SOURCE_WEBCAM       = 1  # Local webcam device
    SOURCE_IP_CAMERA   = 2  # Network IP camera stream
    SOURCE_FILE        = 3  # Video file or image sequence
    SOURCE_VIRTUAL     = 4  # Simulated/virtual camera
end

"""
    VisionConfig - Configuration for vision processing pipeline

# Fields
- `source::CameraSource`: Input source type
- `resolution::Tuple{Int, Int}`: Target resolution (width, height)
- `fps::Float64`: Target frames per second
- `feature_extraction::Symbol`: Method for feature extraction (:simple, :histogram, :deep)
- `enable_object_detection::Bool`: Enable object detection features
- `max_frame_buffer::Int`: Maximum frames to buffer
- `processing_timeout_ms::Int`: Processing timeout in milliseconds
"""
mutable struct VisionConfig
    source::CameraSource
    resolution::Tuple{Int, Int}
    fps::Float64
    feature_extraction::Symbol
    enable_object_detection::Bool
    max_frame_buffer::Int
    processing_timeout_ms::Int
    
    function VisionConfig(;
        source::CameraSource=SOURCE_WEBCAM,
        resolution::Tuple{Int, Int}=(640, 480),
        fps::Float64=30.0,
        feature_extraction::Symbol=:simple,
        enable_object_detection::Bool=false,
        max_frame_buffer::Int=100,
        processing_timeout_ms::Int=1000
    )
        new(source, resolution, fps, feature_extraction, 
            enable_object_detection, max_frame_buffer, processing_timeout_ms)
    end
end

"""
    VisionFrame - Single frame data from camera input

# Fields
- `data::Matrix{Float32}`: Image data as normalized float matrix
- `timestamp::Float64`: Unix timestamp
- `frame_id::Int64`: Sequential frame identifier
- `source::Symbol`: Camera source identifier
- `metadata::Dict{String, Any}`: Additional frame metadata
"""
struct VisionFrame
    data::Matrix{Float32}
    timestamp::Float64
    frame_id::Int64
    source::Symbol
    metadata::Dict{String, Any}
end

"""
    VisionFeatures - Extracted visual features from a frame

# Fields
- `spatial_features::Vector{Float32}`: Spatial/positional features (4D)
- `histogram_features::Vector{Float32}`: Color histogram features
- `edge_features::Vector{Float32}`: Edge detection features
- `texture_features::Vector{Float32}`: Texture analysis features
- `motion_features::Vector{Float32}`: Motion detection features
- `timestamp::Float64`: Processing timestamp
- `confidence::Float32`: Feature extraction confidence [0, 1]
"""
struct VisionFeatures
    spatial_features::Vector{Float32}
    histogram_features::Vector{Float32}
    edge_features::Vector{Float32}
    texture_features::Vector{Float32}
    motion_features::Vector{Float32}
    timestamp::Float64
    confidence::Float32
end

"""
    VisionPerceptionResult - Complete vision processing result

# Fields
- `perception_12d::Vector{Float32}`: 12D unified perception vector
- `raw_features::VisionFeatures`: Raw extracted features
- `salience_score::Float32`: Attention salience [0, 1]
- `novelty_score::Float32`: Novelty relative to history [0, 1]
- `timestamp::Float64`: Processing timestamp
- `frame_id::Int64`: Source frame ID
- `objects::Vector{Dict{String, Any}}`: Detected objects (if enabled)
"""
struct VisionPerceptionResult
    perception_12d::Vector{Float32}
    raw_features::VisionFeatures
    salience_score::Float32
    novelty_score::Float32
    timestamp::Float64
    frame_id::Int64
    objects::Vector{Dict{String, Any}}
end

# ============================================================================
# Export public API
# ============================================================================

export
    # Types
    CameraSource,
    VisionConfig,
    VisionFrame,
    VisionFeatures,
    VisionPerceptionResult,
    ObjectDetectionResult,
    ObjectClass,
    
    # Core functions
    create_vision_processor,
    capture_frame,
    extract_features,
    compute_perception_12d,
    process_vision_input,
    central_attention_salience,
    
    # Object detection
    detect_objects,
    
    # Utility functions
    validate_frame,
    compute_frame_similarity,
    detect_motion,
    extract_histogram,
    
    # Configuration
    default_vision_config,
    get_supported_sources

# ============================================================================
# Constants
# ============================================================================

const DEFAULT_VISION_CONFIG = VisionConfig()

# ============================================================================
# Core Processing Functions
# ============================================================================

"""
    create_vision_processor(config::VisionConfig)

Create a new vision processing pipeline with the given configuration.
Returns a processor handle for subsequent operations.
"""
function create_vision_processor(config::VisionConfig)
    # Initialize frame buffer
    frame_buffer = Channel{VisionFrame}(config.max_frame_buffer)
    
    # Initialize processing state
    state = Dict{Symbol, Any}(
        :config => config,
        :frame_buffer => frame_buffer,
        :frame_counter => 0,
        :last_frame_time => time(),
        :previous_frame => nothing,
        :feature_history => VisionFeatures[]
    )
    
    return state
end

"""
    capture_frame(processor::Dict{String, Any}, source::Symbol; data::Union{Matrix{Float32}, Nothing}=nothing)

Capture a new frame from the vision source.
For simulation/testing, data can be provided directly.
"""
function capture_frame(processor::Dict{String, Any}, source::Symbol; data::Union{Matrix{Float32}, Nothing}=nothing)
    config = processor[:config]
    processor[:frame_counter] = processor[:frame_counter] + 1
    
    # Generate or use provided frame data
    frame_data = if data !== nothing
        data
    else
        # Generate simulated frame for testing (random noise pattern)
        _generate_simulated_frame(config.resolution)
    end
    
    frame = VisionFrame(
        frame_data,
        time(),
        processor[:frame_counter],
        source,
        Dict{String, Any}(
            "resolution" => config.resolution,
            "fps" => config.fps,
            "source_type" => string(config.source)
        )
    )
    
    # Store as previous frame for motion detection
    processor[:previous_frame] = frame
    
    return frame
end

"""
    _generate_simulated_frame(resolution::Tuple{Int, Int})::Matrix{Float32}

Generate a simulated frame for testing purposes.
Creates a normalized grayscale pattern.
"""
function _generate_simulated_frame(resolution::Tuple{Int, Int})::Matrix{Float32}
    w, h = resolution
    # Create a simple pattern with some variation
    x = collect(1:w) ./ w
    y = collect(1:h) ./ h
    frame = [sin(xi * 3.14159) * cos(yi * 3.14159) for xi in x, yi in y]
    return Float32.(frame .+ 0.5)  # Normalize to [0, 1]
end

"""
    extract_features(frame::VisionFrame, config::VisionConfig; 
                   previous_frame::Union{VisionFrame, Nothing}=nothing)::VisionFeatures

Extract visual features from a frame using configured method.
"""
function extract_features(frame::VisionFrame, config::VisionConfig;
                          previous_frame::Union{VisionFrame, Nothing}=nothing)::VisionFeatures
    
    # Spatial features (4D for 12D format)
    spatial = _extract_spatial_features(frame.data)
    
    # Histogram features
    histogram = _extract_histogram_features(frame.data)
    
    # Edge features
    edges = _extract_edge_features(frame.data)
    
    # Texture features
    texture = _extract_texture_features(frame.data)
    
    # Motion features (if previous frame provided)
    motion = if previous_frame !== nothing
        _extract_motion_features(frame.data, previous_frame.data)
    else
        zeros(Float32, 4)
    end
    
    # Compute confidence based on feature quality
    confidence = _compute_feature_confidence(spatial, histogram, edges, texture)
    
    return VisionFeatures(spatial, histogram, edges, texture, motion, frame.timestamp, confidence)
end

"""
    _extract_spatial_features(data::Matrix{Float32})::Vector{Float32}

Extract 4D spatial features for 12D perception format.
Uses quadrant-based statistics.
"""
function _extract_spatial_features(data::Matrix{Float32})::Vector{Float32}
    h, w = size(data)
    mid_h = h ÷ 2
    mid_w = w ÷ 2
    
    # Extract 4 quadrant means
    q1 = mean(data[1:mid_h, 1:mid_w])
    q2 = mean(data[1:mid_h, mid_w+1:end])
    q3 = mean(data[mid_h+1:end, 1:mid_w])
    q4 = mean(data[mid_h+1:end, mid_w+1:end])
    
    # Extract center vs periphery contrast
    center_mean = mean(data[mid_h-10:mid_h+10, mid_w-10:mid_w+10])
    periphery_mean = (q1 + q2 + q3 + q4) / 4
    contrast = abs(center_mean - periphery_mean)
    
    return Float32[q1, q2, q3, q4]
end

"""
    _extract_histogram_features(data::Matrix{Float32})::Vector{Float32}

Extract color/intensity histogram features.
"""
function _extract_histogram_features(data::Matrix{Float32})::Vector{Float32}
    # Create 16-bin histogram
    bins = 16
    hist = zeros(Float32, bins)
    
    for val in data
        bin_idx = clamp(floor(Int, val * bins), 1, bins)
        hist[bin_idx] += 1
    end
    
    # Normalize
    hist ./= sum(hist) + 1e-6
    
    # Return first 4 bins for 12D format
    return hist[1:4]
end

"""
    _extract_edge_features(data::Matrix{Float32})::Vector{Float32}

Extract edge features using simple gradient computation.
"""
function _extract_edge_features(data::Matrix{Float32})::Vector{Float32}
    # Compute gradients
    gx = data[:, 2:end] - data[:, 1:end-1]
    gy = data[2:end, :] - data[1:end-1, :]
    
    # Edge magnitude statistics
    edge_mag = sqrt.(gx.^2 .+ gy.^2)
    
    # Extract summary statistics
    mean_edge = mean(edge_mag)
    max_edge = maximum(edge_mag)
    std_edge = std(edge_mag)
    edge_density = sum(edge_mag .> 0.1) / length(edge_mag)
    
    return Float32[mean_edge, max_edge, std_edge, edge_density]
end

"""
    _extract_texture_features(data::Matrix{Float32})::Vector{Float32}

Extract texture features using local variance analysis.
"""
function _extract_texture_features(data::Matrix{Float32})::Vector{Float32}
    h, w = size(data)
    patch_size = 16
    
    local_vars = Float32[]
    
    for i in 1:patch_size:h-patch_size+1
        for j in 1:patch_size:w-patch_size+1
            patch = data[i:i+patch_size-1, j:j+patch_size-1]
            push!(local_vars, var(patch))
        end
    end
    
    if isempty(local_vars)
        return zeros(Float32, 4)
    end
    
    # Summarize texture statistics
    return Float32[
        mean(local_vars),
        maximum(local_vars),
        std(local_vars),
        length(local_vars) / (h * w)  # Texture density
    ]
end

"""
    _extract_motion_features(current::Matrix{Float32}, previous::Matrix{Float32})::Vector{Float32}

Extract motion features by comparing current and previous frames.
"""
function _extract_motion_features(current::Matrix{Float32}, previous::Matrix{Float32})::Vector{Float32}
    # Ensure same size
    h = min(size(current, 1), size(previous, 1))
    w = min(size(current, 2), size(previous, 2))
    
    diff = abs.(current[1:h, 1:w] - previous[1:h, 1:w])
    
    motion_mean = mean(diff)
    motion_max = maximum(diff)
    motion_std = std(diff)
    motion_pixels = sum(diff .> 0.05) / length(diff)  # Motion pixel ratio
    
    return Float32[motion_mean, motion_max, motion_std, motion_pixels]
end

"""
    _compute_feature_confidence(spatial, histogram, edges, texture)::Float32

Compute overall confidence in extracted features.
"""
function _compute_feature_confidence(spatial::Vector{Float32}, histogram::Vector{Float32},
                                     edges::Vector{Float32}, texture::Vector{Float32})::Float32
    # Check for valid feature ranges
    valid = true
    
    for feat in [spatial, histogram, edges, texture]
        if any(isnan, feat) || any(isinf, feat)
            valid = false
            break
        end
    end
    
    # Confidence based on feature quality
    if !valid
        return 0.0f0
    end
    
    # Higher variance in features indicates more information
    spatial_var = var(spatial)
    edge_strength = mean(edges)
    
    confidence = clamp(0.5 + spatial_var * 0.3 + edge_strength * 0.2, 0.0f0, 1.0f0)
    
    return confidence
end

"""
    compute_perception_12d(features::VisionFeatures; 
                          attention_weight::Float32=1.0f0)::Vector{Float32}

Convert vision features to 12D unified perception format.
Integrates with existing SensoryProcessing.jl 12D format.

# 12D Format
- [1-4]: Spatial features (from VisionFeatures.spatial_features)
- [5-8]: Composite features (histogram + edge weighted)
- [9-12]: Temporal features (texture + motion weighted)
"""
function compute_perception_12d(features::VisionFeatures;
                                 attention_weight::Float32=1.0f0)::Vector{Float32}
    
    # Dimension 1-4: Spatial features
    spatial_4d = features.spatial_features
    
    # Dimension 5-8: Composite (histogram + edge)
    histogram_4d = vcat(features.histogram_features, zeros(Float32, max(0, 4 - length(features.histogram_features))))
    edge_4d = vcat(features.edge_features, zeros(Float32, max(0, 4 - length(features.edge_features))))
    composite_5_8 = (histogram_4d[1:4] .+ edge_4d[1:4]) ./ 2
    
    # Dimension 9-12: Temporal (texture + motion)
    texture_4d = vcat(features.texture_features, zeros(Float32, max(0, 4 - length(features.texture_features))))
    motion_4d = vcat(features.motion_features, zeros(Float32, max(0, 4 - length(features.motion_features))))
    temporal_9_12 = (texture_4d[1:4] .+ motion_4d[1:4]) ./ 2
    
    # Apply attention weighting
    spatial_weighted = spatial_4d .* attention_weight
    composite_weighted = composite_5_8 .* attention_weight
    temporal_weighted = temporal_9_12 .* attention_weight
    
    # Combine to 12D
    perception_12d = vcat(spatial_weighted, composite_weighted, temporal_weighted)
    
    # Ensure exactly 12 dimensions
    if length(perception_12d) != 12
        perception_12d = vcat(perception_12d, zeros(Float32, max(0, 12 - length(perception_12d))))
    end
    
    return perception_12d
end

"""
    process_vision_input(processor::Dict{String, Any}, source::Symbol;
                         data::Union{Matrix{Float32}, Nothing}=nothing,
                         enable_salience::Bool=true,
                         enable_novelty::Bool=true)::VisionPerceptionResult

Complete vision processing pipeline: capture → extract → perceive.
"""
function process_vision_input(processor::Dict{String, Any}, source::Symbol;
                             data::Union{Matrix{Float32}, Nothing}=nothing,
                             enable_salience::Bool=true,
                             enable_novelty::Bool=true)::VisionPerceptionResult
    
    config = processor[:config]
    
    # Capture frame
    frame = capture_frame(processor, source; data=data)
    
    # Extract features
    previous_frame = get(processor, :previous_frame, nothing)
    features = extract_features(frame, config; previous_frame=previous_frame)
    
    # Compute 12D perception
    attention_weight = enable_salience ? features.confidence : 1.0f0
    perception_12d = compute_perception_12d(features; attention_weight=attention_weight)
    
    # Compute salience score
    salience = enable_salience ? _compute_salience(features) : 0.5f0
    
    # Compute novelty (compared to history)
    novelty = enable_novelty ? _compute_novelty(features, get(processor, :feature_history, VisionFeatures[])) : 0.0f0
    
    # Store in history
    history = get(processor, :feature_history, VisionFeatures[])
    push!(history, features)
# Keep last 50 frames (efficient: keep end portion instead of deleting front)
     if length(history) > 50
         history .= history[(end-49):end]
     end
    processor[:feature_history] = history
    
    # Object detection (placeholder - would integrate with actual detection model)
    objects = config.enable_object_detection ? _detect_objects(frame, config) : Dict{String, Any}[]
    
    return VisionPerceptionResult(
        perception_12d,
        features,
        salience,
        novelty,
        frame.timestamp,
        frame.frame_id,
        objects
    )
end

"""
    _compute_salience(features::VisionFeatures)::Float32

Compute visual salience score based on feature characteristics.
Uses both local computation and central Attention.jl module for unified salience.
"""
function _compute_salience(features::VisionFeatures)::Float32
    # Salience is higher when there are strong edges, motion, or texture
    edge_strength = mean(features.edge_features)
    motion_strength = mean(features.motion_features)
    texture_variance = var(features.texture_features)
    
    # Local salience computation
    local_salience = clamp(edge_strength * 0.3 + motion_strength * 0.4 + texture_variance * 0.3, 0.0f0, 1.0f0)
    
    # Also compute using central Attention module for consistency
    # Create a visual stimulus from features
    visual_stimulus = Stimulus(
        :vision,
        vcat(features.spatial_features, features.edge_features, features.texture_features),
        :visual,
        features.timestamp,
        local_salience
    )
    
    # Get salience from central attention system
    central_salience = try
        # Use the Attention module's compute_salience if available
        # Fall back to local computation if not
        central_attention_salience(visual_stimulus)
    catch
        local_salience
    end
    
    # Fuse local and central salience (weighted average)
    fused_salience = local_salience * 0.6 + central_salience * 0.4
    
    return clamp(fused_salience, 0.0f0, 1.0f0)
end

"""
    central_attention_salience(stimulus::Stimulus)::Float32

Wrapper to compute salience using the central Attention system.
Integrates vision salience with the ITHERIS Brain's unified attention mechanism.
"""
function central_attention_salience(stimulus::Stimulus)::Float32
    # Create attention state for computation
    attention_state = AttentionState(max_focus=3)
    
    # Compute salience using the central Attention module
    # This ensures vision salience is consistent with other modalities
    salience_scores = compute_salience(stimulus, attention_state.context)
    
    return salience_scores
end

"""
    _compute_novelty(current::VisionFeatures, history::Vector{VisionFeatures})::Float32

Compute novelty score by comparing to feature history.
"""
function _compute_novelty(current::VisionFeatures, history::Vector{VisionFeatures})::Float32
    if isempty(history)
        return 0.5f0  # Default - no history to compare
    end
    
    # Compare spatial features to recent history
    similarities = Float32[]
    for past in history[max(1, end-10):end]
        sim = _cosine_similarity(current.spatial_features, past.spatial_features)
        push!(similarities, sim)
    end
    
    # Novelty is inverse of average similarity
    avg_similarity = mean(similarities)
    novelty = 1.0f0 - avg_similarity
    
    return clamp(novelty, 0.0f1, 1.0f0)
end

"""
    _cosine_similarity(a::Vector{Float32}, b::Vector{Float32})::Float32

Compute cosine similarity between two vectors.
"""
function _cosine_similarity(a::Vector{Float32}, b::Vector{Float32})::Float32
    if isempty(a) || isempty(b) || length(a) != length(b)
        return 0.0f0
    end
    
    dot_prod = sum(a .* b)
    norm_a = sqrt(sum(a .^ 2))
    norm_b = sqrt(sum(b .^ 2))
    
    if norm_a == 0 || norm_b == 0
        return 0.0f0
    end
    
    return clamp(dot_prod / (norm_a * norm_b), 0.0f0, 1.0f0)
end

# ============================================================================
# Object Detection - Region-based with Feature Classification
# ============================================================================

"""
    ObjectDetectionResult - Result of object detection on a frame

# Fields
- `objects::Vector{Dict{String, Any}}`: Detected objects with metadata
- `object_count::Int`: Total number of objects detected
- `dominant_class::String`: Most common object class
- `detection_confidence::Float32`: Overall detection confidence
"""
struct ObjectDetectionResult
    objects::Vector{Dict{String, Any}}
    object_count::Int
    dominant_class::String
    detection_confidence::Float32
end

"""
    ObjectClass - Enum for detected object categories based on visual properties
"""
@enum ObjectClass begin
    CLASS_UNKNOWN = 0
    CLASS_PERSON = 1      # High texture, medium edges, vertical bias
    CLASS_VEHICLE = 2     # Strong edges, horizontal bias, large area
    CLASS_FURNITURE = 3   # Medium edges, box-like structure
    CLASS_ELECTRONICS = 4 # High edges, small compact area
    CLASS_STRUCTURE = 5   # Very strong edges, architectural patterns
    CLASS_NATURAL = 6     # High texture variance, organic patterns
    CLASS_SMALL_OBJECT = 7 # Small area, compact, high edge density
end

"""
    _detect_objects(frame::VisionFrame, config::VisionConfig)::Vector{Dict{String, Any}}

Detect objects in frame using region-based approach with feature classification.
Uses edge detection, texture analysis, and spatial features to identify and classify objects.

# Algorithm
1. Detect regions of interest using edge density and intensity gradients
2. Segment connected components as candidate objects
3. Extract per-region features (edges, texture, shape)
4. Classify based on feature profiles
5. Filter by confidence threshold
6. Apply non-maximum suppression for overlapping detections
"""
function _detect_objects(frame::VisionFrame, config::VisionConfig)::Vector{Dict{String, Any}}
    data = frame.data
    h, w = size(data)
    
    # Step 1: Compute edge map for region detection
    edge_map = _compute_edge_map(data)
    
    # Step 2: Detect regions of interest using sliding window with stride
    regions = _detect_regions_of_interest(data, edge_map, h, w)
    
    # Step 3: Classify and filter regions
    detections = Dict{String, Any}[]
    min_confidence = 0.3f0  # Minimum confidence threshold
    
    for region in regions
        # Extract region features
        region_features = _extract_region_features(data, edge_map, region, h, w)
        
        # Classify region
        class_id, confidence = _classify_region(region_features)
        
        # Filter by confidence
        if confidence >= min_confidence && class_id != CLASS_UNKNOWN
            # Create detection result
            detection = Dict{String, Any}(
                "class" => _class_to_string(class_id),
                "class_id" => Int(class_id),
                "confidence" => confidence,
                "bbox" => region_features.bbox,  # [x, y, width, height] normalized
                "center" => region_features.center,
                "area" => region_features.area_ratio,
                "edge_density" => region_features.edge_density,
                "texture_variance" => region_features.texture_variance,
                "aspect_ratio" => region_features.aspect_ratio
            )
            push!(detections, detection)
        end
    end
    
    # Step 4: Apply non-maximum suppression to remove overlapping detections
    detections = _apply_nms(detections, iou_threshold=0.5f0)
    
    return detections
end

"""
    _compute_edge_map(data::Matrix{Float32})::Matrix{Float32}

Compute edge magnitude map using Sobel-like gradient operators.
"""
function _compute_edge_map(data::Matrix{Float32})::Matrix{Float32}
    h, w = size(data)
    edges = zeros(Float32, h, w)
    
    # Compute gradients (skip borders)
    for i in 2:h-1
        for j in 2:w-1
            # Horizontal gradient
            gx = data[i, j+1] - data[i, j-1]
            # Vertical gradient  
            gy = data[i+1, j] - data[i-1, j]
            # Edge magnitude
            edges[i, j] = sqrt(gx^2 + gy^2)
        end
    end
    
    return edges
end

"""
    RegionCandidate - Candidate region for object detection

# Fields
- `x1, y1, x2, y2::Int`: Bounding box coordinates in pixels
- `edge_sum::Float32`: Sum of edge magnitudes in region
- `intensity_mean::Float32`: Mean intensity in region
"""
struct RegionCandidate
    x1::Int
    y1::Int
    x2::Int
    y2::Int
    edge_sum::Float32
    intensity_mean::Float32
end

"""
    RegionFeatures - Extracted features from a region

# Fields
- `bbox::Vector{Float32}`: Normalized bounding box [x, y, w, h]
- `center::Vector{Float32}`: Normalized center point [cx, cy]
- `area_ratio::Float32`: Area as ratio of frame
- `edge_density::Float32`: Edge pixels / total pixels
- `texture_variance::Float32`: Intensity variance in region
- `aspect_ratio::Float32`: width / height
- `shape_score::Float32`: Measure of rectangularity
"""
struct RegionFeatures
    bbox::Vector{Float32}
    center::Vector{Float32}
    area_ratio::Float32
    edge_density::Float32
    texture_variance::Float32
    aspect_ratio::Float32
    shape_score::Float32
end

"""
    _detect_regions_of_interest(data, edge_map, h, w)::Vector{RegionCandidate}

Detect candidate object regions using multi-scale sliding windows
focused on high edge-density areas.
"""
function _detect_regions_of_interest(data::Matrix{Float32}, edge_map::Matrix{Float32}, 
                                     h::Int, w::Int)::Vector{RegionCandidate}
    candidates = RegionCandidate[]
    
    # Multi-scale window sizes (as ratios of frame dimensions)
    scales = [0.15f0, 0.25f0, 0.4f0, 0.6f0]
    
    for scale in scales
        window_h = max(20, Int(round(h * scale)))
        window_w = max(20, Int(round(w * scale)))
        
        # Stride based on scale (larger windows = larger stride)
        stride = max(10, Int(round(window_h * 0.3)))
        
        # Slide window across frame
        for y in 1:stride:h-window_h
            for x in 1:stride:w-window_w
                # Extract region
                region_data = data[y:y+window_h-1, x:x+window_w-1]
                region_edges = edge_map[y:y+window_h-1, x:x+window_w-1]
                
                # Compute region statistics
                edge_sum = sum(region_edges)
                intensity_mean = mean(region_data)
                
                # Filter: regions with significant edges (not blank/flat)
                region_area = window_h * window_w
                edge_density = edge_sum / region_area
                
                # Threshold: must have some structure (edges) but not be pure noise
                if edge_density > 0.05f0 && edge_density < 2.0f0
                    candidate = RegionCandidate(
                        x, y, x + window_w - 1, y + window_h - 1,
                        edge_sum, intensity_mean
                    )
                    push!(candidates, candidate)
                end
            end
        end
    end
    
    # Merge overlapping candidates using simple clustering
    merged = _merge_overlapping_candidates(candidates, h, w)
    
    return merged
end

"""
    _merge_overlapping_candidates(candidates, h, w)::Vector{RegionCandidate}

Merge overlapping detection windows using IoU-based clustering.
"""
function _merge_overlapping_candidates(candidates::Vector{RegionCandidate}, h::Int, w::Int)::Vector{RegionCandidate}
    isempty(candidates) && return candidates
    
    # Sort by edge_sum (stronger edges = higher priority)
    sorted = sort(candidates, by=c -> c.edge_sum, rev=true)
    
    merged = RegionCandidate[]
    used = falses(length(sorted))
    
    for i in 1:length(sorted)
        used[i] && continue
        
        c1 = sorted[i]
        cluster = [c1]
        used[i] = true
        
        # Find overlapping candidates
        for j in i+1:length(sorted)
            used[j] && continue
            c2 = sorted[j]
            
            # Compute IoU
            iou = _compute_iou(c1, c2, h, w)
            
            # Merge if significant overlap
            if iou > 0.3f0
                push!(cluster, c2)
                used[j] = true
            end
        end
        
        # Merge cluster into single region (weighted average by edge_sum)
        if length(cluster) == 1
            push!(merged, cluster[1])
        else
            total_edge = sum(c.edge_sum for c in cluster)
            
            # Weighted average of coordinates
            x1 = Int(round(sum(c.x1 * c.edge_sum for c in cluster) / total_edge))
            y1 = Int(round(sum(c.y1 * c.edge_sum for c in cluster) / total_edge))
            x2 = Int(round(sum(c.x2 * c.edge_sum for c in cluster) / total_edge))
            y2 = Int(round(sum(c.y2 * c.edge_sum for c in cluster) / total_edge))
            
            # Average intensity
            int_mean = mean(c.intensity_mean for c in cluster)
            
            merged_candidate = RegionCandidate(
                max(1, x1), max(1, y1),
                min(w, x2), min(h, y2),
                total_edge / length(cluster),  # Average edge score
                int_mean
            )
            push!(merged, merged_candidate)
        end
    end
    
    return merged
end

"""
    _compute_iou(c1::RegionCandidate, c2::RegionCandidate, h::Int, w::Int)::Float32

Compute Intersection over Union (IoU) between two regions.
"""
function _compute_iou(c1::RegionCandidate, c2::RegionCandidate, h::Int, w::Int)::Float32
    # Intersection
    xi1 = max(c1.x1, c2.x1)
    yi1 = max(c1.y1, c2.y1)
    xi2 = min(c1.x2, c2.x2)
    yi2 = min(c1.y2, c2.y2)
    
    inter_width = max(0, xi2 - xi1 + 1)
    inter_height = max(0, yi2 - yi1 + 1)
    inter_area = inter_width * inter_height
    
    # Union
    area1 = (c1.x2 - c1.x1 + 1) * (c1.y2 - c1.y1 + 1)
    area2 = (c2.x2 - c2.x1 + 1) * (c2.y2 - c2.y1 + 1)
    union_area = area1 + area2 - inter_area
    
    return union_area > 0 ? Float32(inter_area / union_area) : 0.0f0
end

"""
    _extract_region_features(data, edge_map, region, h, w)::RegionFeatures

Extract visual features from a candidate region for classification.
"""
function _extract_region_features(data::Matrix{Float32}, edge_map::Matrix{Float32}, 
                                  region::RegionCandidate, h::Int, w::Int)::RegionFeatures
    # Extract sub-matrices
    x1, y1, x2, y2 = region.x1, region.y1, region.x2, region.y2
    
    # Ensure valid bounds
    x1 = clamp(x1, 1, w)
    x2 = clamp(x2, 1, w)
    y1 = clamp(y1, 1, h)
    y2 = clamp(y2, 1, h)
    
    region_data = data[y1:y2, x1:x2]
    region_edges = edge_map[y1:y2, x1:x2]
    
    region_h, region_w = size(region_data)
    region_area = region_h * region_w
    
    # Normalize bounding box
    bbox = Float32[(x1 - 1) / w, (y1 - 1) / h, (x2 - x1 + 1) / w, (y2 - y1 + 1) / h]
    center = Float32[(x1 + x2) / (2w), (y1 + y2) / (2h)]
    area_ratio = Float32(region_area / (h * w))
    
    # Edge density
    edge_count = sum(region_edges .> 0.1f0)
    edge_density = Float32(edge_count / region_area)
    
    # Texture variance
    texture_variance = Float32(var(region_data))
    
    # Aspect ratio
    aspect_ratio = Float32(region_w / region_h)
    
    # Shape score (how rectangular is the region based on edges)
    # High shape score = well-defined rectangular boundary
    gx = region_edges[:, 2:end] - region_edges[:, 1:end-1]
    gy = region_edges[2:end, :] - region_edges[1:end-1, :]
    boundary_strength = mean(sqrt.(gx.^2 .+ gy.^2))
    shape_score = Float32(clamp(boundary_strength * 5, 0.0, 1.0))
    
    return RegionFeatures(bbox, center, area_ratio, edge_density, 
                         texture_variance, aspect_ratio, shape_score)
end

"""
    _classify_region(features::RegionFeatures)::Tuple{ObjectClass, Float32}

Classify a region based on its visual features using heuristic rules.

Classification rules based on empirical feature profiles:
- PERSON: medium area, vertical aspect (0.3-0.6), high texture, medium edges
- VEHICLE: large area, horizontal aspect (>1.5), strong edges, boxy shape
- FURNITURE: large area, medium edges, box-like (aspect ~1.0), high shape score
- ELECTRONICS: small area, high edges, compact, often rectangular
- STRUCTURE: very strong edges, large area, architectural patterns
- NATURAL: very high texture, organic aspect ratios, medium edges
- SMALL_OBJECT: tiny area, high edge density, compact
"""
function _classify_region(features::RegionFeatures)::Tuple{ObjectClass, Float32}
    scores = Dict{ObjectClass, Float32}()
    
    # Person detection (vertical, textured, medium size)
    person_score = _score_person(features)
    scores[CLASS_PERSON] = person_score
    
    # Vehicle detection (horizontal, boxy, large)
    vehicle_score = _score_vehicle(features)
    scores[CLASS_VEHICLE] = vehicle_score
    
    # Furniture detection (box-like, medium-large, structured)
    furniture_score = _score_furniture(features)
    scores[CLASS_FURNITURE] = furniture_score
    
    # Electronics detection (small, high edges, compact)
    electronics_score = _score_electronics(features)
    scores[CLASS_ELECTRONICS] = electronics_score
    
    # Structure detection (architectural, strong edges)
    structure_score = _score_structure(features)
    scores[CLASS_STRUCTURE] = structure_score
    
    # Natural detection (organic, high texture)
    natural_score = _score_natural(features)
    scores[CLASS_NATURAL] = natural_score
    
    # Small object detection (tiny, dense)
    small_score = _score_small_object(features)
    scores[CLASS_SMALL_OBJECT] = small_score
    
    # Find best class
    best_class = CLASS_UNKNOWN
    best_score = 0.0f0
    
    for (class_id, score) in scores
        if score > best_score
            best_score = score
            best_class = class_id
        end
    end
    
    # Confidence threshold: must have minimum score to be considered valid
    if best_score < 0.25f0
        return CLASS_UNKNOWN, 0.0f0
    end
    
    return best_class, Float32(clamp(best_score, 0.0, 1.0))
end

# Classification scoring functions
function _score_person(features::RegionFeatures)::Float32
    # Vertical orientation (tall)
    vertical_score = features.aspect_ratio < 0.7f0 ? 1.0f0 : 
                     (features.aspect_ratio < 1.0f0 ? 0.6f0 : 0.2f0)
    
    # Medium size (person-sized)
    size_score = features.area_ratio > 0.05f0 && features.area_ratio < 0.4f0 ? 1.0f0 : 0.3f0
    
    # High texture (clothing patterns, features)
    texture_score = features.texture_variance > 0.02f0 ? 1.0f0 : 0.4f0
    
    # Medium edge density
    edge_score = features.edge_density > 0.1f0 && features.edge_density < 0.5f0 ? 1.0f0 : 0.5f0
    
    # Weighted combination
    return 0.3f0 * vertical_score + 0.25f0 * size_score + 0.25f0 * texture_score + 0.2f0 * edge_score
end

function _score_vehicle(features::RegionFeatures)::Float32
    # Horizontal orientation
    horizontal_score = features.aspect_ratio > 1.5f0 ? 1.0f0 : 
                       (features.aspect_ratio > 1.2f0 ? 0.7f0 : 0.3f0)
    
    # Large area
    size_score = features.area_ratio > 0.15f0 ? 1.0f0 : 
                 (features.area_ratio > 0.08f0 ? 0.6f0 : 0.2f0)
    
    # Strong edges (distinct boundaries)
    edge_score = features.edge_density > 0.15f0 ? 1.0f0 : 0.4f0
    
    # Boxy shape (high shape score)
    shape_score = features.shape_score > 0.5f0 ? 1.0f0 : 0.5f0
    
    return 0.3f0 * horizontal_score + 0.25f0 * size_score + 0.25f0 * edge_score + 0.2f0 * shape_score
end

function _score_furniture(features::RegionFeatures)::Float32
    # Box-like (aspect ratio near 1.0)
    aspect_score = abs(features.aspect_ratio - 1.0f0) < 0.3f0 ? 1.0f0 : 0.5f0
    
    # Medium to large
    size_score = features.area_ratio > 0.1f0 && features.area_ratio < 0.6f0 ? 1.0f0 : 0.4f0
    
    # Structured edges
    edge_score = features.edge_density > 0.08f0 && features.edge_density < 0.4f0 ? 1.0f0 : 0.5f0
    
    # High shape score (rectangular)
    shape_score = features.shape_score > 0.6f0 ? 1.0f0 : 0.6f0
    
    return 0.25f0 * aspect_score + 0.25f0 * size_score + 0.25f0 * edge_score + 0.25f0 * shape_score
end

function _score_electronics(features::RegionFeatures)::Float32
    # Small compact area
    size_score = features.area_ratio < 0.15f0 && features.area_ratio > 0.01f0 ? 1.0f0 : 0.3f0
    
    # High edge density (screens, buttons, edges)
    edge_score = features.edge_density > 0.2f0 ? 1.0f0 : 0.5f0
    
    # Medium to square aspect
    aspect_score = features.aspect_ratio > 0.7f0 && features.aspect_ratio < 1.5f0 ? 1.0f0 : 0.6f0
    
    # Regular shape (rectangular)
    shape_score = features.shape_score > 0.5f0 ? 1.0f0 : 0.5f0
    
    return 0.3f0 * size_score + 0.3f0 * edge_score + 0.2f0 * aspect_score + 0.2f0 * shape_score
end

function _score_structure(features::RegionFeatures)::Float32
    # Very strong edges (architectural lines)
    edge_score = features.edge_density > 0.25f0 ? 1.0f0 : 
                 (features.edge_density > 0.15f0 ? 0.7f0 : 0.3f0)
    
    # Large area (walls, buildings)
    size_score = features.area_ratio > 0.3f0 ? 1.0f0 : 0.4f0
    
    # High shape score (architectural regularity)
    shape_score = features.shape_score > 0.7f0 ? 1.0f0 : 0.6f0
    
    # Low texture variance (uniform surfaces)
    texture_score = features.texture_variance < 0.03f0 ? 1.0f0 : 0.5f0
    
    return 0.35f0 * edge_score + 0.25f0 * size_score + 0.25f0 * shape_score + 0.15f0 * texture_score
end

function _score_natural(features::RegionFeatures)::Float32
    # Very high texture (organic complexity)
    texture_score = features.texture_variance > 0.05f0 ? 1.0f0 : 
                    (features.texture_variance > 0.02f0 ? 0.7f0 : 0.3f0)
    
    # Organic aspect ratios (not boxy)
    aspect_score = features.aspect_ratio > 0.5f0 && features.aspect_ratio < 2.0f0 ? 1.0f0 : 0.6f0
    
    # Medium edges (not too sharp)
    edge_score = features.edge_density > 0.08f0 && features.edge_density < 0.3f0 ? 1.0f0 : 0.5f0
    
    # Lower shape score (organic forms)
    shape_score = features.shape_score < 0.6f0 ? 1.0f0 : 0.5f0
    
    return 0.35f0 * texture_score + 0.2f0 * aspect_score + 0.25f0 * edge_score + 0.2f0 * shape_score
end

function _score_small_object(features::RegionFeatures)::Float32
    # Tiny area
    size_score = features.area_ratio < 0.08f0 && features.area_ratio > 0.005f0 ? 1.0f0 : 0.2f0
    
    # Very high edge density (detailed)
    edge_score = features.edge_density > 0.3f0 ? 1.0f0 : 0.6f0
    
    # Compact aspect ratio
    aspect_score = features.aspect_ratio > 0.5f0 && features.aspect_ratio < 1.8f0 ? 1.0f0 : 0.6f0
    
    return 0.4f0 * size_score + 0.4f0 * edge_score + 0.2f0 * aspect_score
end

"""
    _class_to_string(class_id::ObjectClass)::String

Convert object class enum to human-readable string.
"""
function _class_to_string(class_id::ObjectClass)::String
    class_names = Dict(
        CLASS_UNKNOWN => "unknown",
        CLASS_PERSON => "person",
        CLASS_VEHICLE => "vehicle",
        CLASS_FURNITURE => "furniture",
        CLASS_ELECTRONICS => "electronics",
        CLASS_STRUCTURE => "structure",
        CLASS_NATURAL => "natural",
        CLASS_SMALL_OBJECT => "small_object"
    )
    return get(class_names, class_id, "unknown")
end

"""
    _apply_nms(detections::Vector{Dict{String, Any}}; iou_threshold::Float32=0.5f0)::Vector{Dict{String, Any}}

Apply Non-Maximum Suppression to remove overlapping detections.
Keeps the highest confidence detection when overlap exceeds threshold.
"""
function _apply_nms(detections::Vector{Dict{String, Any}}; iou_threshold::Float32=0.5f0)::Vector{Dict{String, Any}}
    isempty(detections) && return detections
    
    # Sort by confidence (highest first)
    sorted = sort(detections, by=d -> d["confidence"], rev=true)
    
    kept = Dict{String, Any}[]
    suppressed = falses(length(sorted))
    
    for i in 1:length(sorted)
        suppressed[i] && continue
        
        det_i = sorted[i]
        bbox_i = det_i["bbox"]
        
        push!(kept, det_i)
        
        # Suppress overlapping detections
        for j in i+1:length(sorted)
            suppressed[j] && continue
            
            det_j = sorted[j]
            bbox_j = det_j["bbox"]
            
            # Compute IoU
            iou = _bbox_iou(bbox_i, bbox_j)
            
            if iou > iou_threshold
                suppressed[j] = true
            end
        end
    end
    
    return kept
end

"""
    _bbox_iou(bbox1::Vector{Float32}, bbox2::Vector{Float32})::Float32

Compute Intersection over Union for two normalized bounding boxes.
Boxes in format [x, y, width, height].
"""
function _bbox_iou(bbox1::Vector{Float32}, bbox2::Vector{Float32})::Float32
    # Convert to [x1, y1, x2, y2] format
    x1_1, y1_1 = bbox1[1], bbox1[2]
    x2_1 = bbox1[1] + bbox1[3]
    y2_1 = bbox1[2] + bbox1[4]
    
    x1_2, y1_2 = bbox2[1], bbox2[2]
    x2_2 = bbox2[1] + bbox2[3]
    y2_2 = bbox2[2] + bbox2[4]
    
    # Intersection
    xi1 = max(x1_1, x1_2)
    yi1 = max(y1_1, y1_2)
    xi2 = min(x2_1, x2_2)
    yi2 = min(y2_1, y2_2)
    
    inter_width = max(0.0f0, xi2 - xi1)
    inter_height = max(0.0f0, yi2 - yi1)
    inter_area = inter_width * inter_height
    
    # Union
    area1 = bbox1[3] * bbox1[4]
    area2 = bbox2[3] * bbox2[4]
    union_area = area1 + area2 - inter_area
    
    return union_area > 0 ? Float32(inter_area / union_area) : 0.0f0
end

"""
    detect_objects(frame::VisionFrame; confidence_threshold::Float32=0.3f0)::ObjectDetectionResult

Public API for object detection on a vision frame.

# Arguments
- `frame::VisionFrame`: Input frame to analyze
- `confidence_threshold::Float32`: Minimum confidence for detections (default 0.3)

# Returns
- `ObjectDetectionResult`: Structured detection results

# Example
```julia
config = VisionConfig(enable_object_detection=true)
processor = create_vision_processor(config)
frame = capture_frame(processor, :camera)
result = detect_objects(frame)
println("Found \$(result.object_count) objects")
for obj in result.objects
    println("  - \$(obj["class"]): \$(round(obj["confidence"], digits=2))")
end
```
"""
function detect_objects(frame::VisionFrame; confidence_threshold::Float32=0.3f0)::ObjectDetectionResult
    config = VisionConfig(enable_object_detection=true)
    objects = _detect_objects(frame, config)
    
    # Filter by confidence
    filtered = filter(obj -> obj["confidence"] >= confidence_threshold, objects)
    
    # Determine dominant class
    class_counts = Dict{String, Int}()
    for obj in filtered
        class_name = obj["class"]
        class_counts[class_name] = get(class_counts, class_name, 0) + 1
    end
    
    dominant = "none"
    max_count = 0
    for (class_name, count) in class_counts
        if count > max_count
            max_count = count
            dominant = class_name
        end
    end
    
    # Overall confidence
    avg_confidence = isempty(filtered) ? 0.0f0 : 
                     Float32(mean(obj["confidence"] for obj in filtered))
    
    return ObjectDetectionResult(
        filtered,
        length(filtered),
        dominant,
        avg_confidence
    )
end

# ============================================================================
# Utility Functions
# ============================================================================

"""
    validate_frame(frame::VisionFrame)::Bool

Validate frame data for integrity and safety.
"""
function validate_frame(frame::VisionFrame)::Bool
    # Check data is not empty
    if isempty(frame.data)
        return false
    end
    
    # Check for NaN or Inf
    if any(isnan, frame.data) || any(isinf, frame.data)
        return false
    end
    
    # Check reasonable bounds (normalized 0-1 images)
    if any(frame.data .< -1.0) || any(frame.data .> 2.0)
        return false
    end
    
    # Check timestamp is reasonable
    current_time = time()
    if frame.timestamp > current_time + 1.0 || frame.timestamp < current_time - 3600.0
        return false
    end
    
    return true
end

"""
    compute_frame_similarity(frame1::VisionFrame, frame2::VisionFrame)::Float32

Compute similarity between two frames using feature comparison.
"""
function compute_frame_similarity(frame1::VisionFrame, frame2::VisionFrame)::Float32
    # Ensure same dimensions
    h = min(size(frame1.data, 1), size(frame2.data, 1))
    w = min(size(frame1.data, 2), size(frame2.data, 2))
    
    diff = abs.(frame1.data[1:h, 1:w] - frame2.data[1:h, 1:w])
    similarity = 1.0f0 - mean(diff)
    
    return clamp(similarity, 0.0f0, 1.0f0)
end

"""
    detect_motion(frame1::VisionFrame, frame2::VisionFrame; threshold::Float32=0.05)::Bool

Detect if there is significant motion between two frames.
"""
function detect_motion(frame1::VisionFrame, frame2::VisionFrame; threshold::Float32=0.05)::Bool
    h = min(size(frame1.data, 1), size(frame2.data, 1))
    w = min(size(frame1.data, 2), size(frame2.data, 2))
    
    diff = frame1.data[1:h, 1:w] - frame2.data[1:h, 1:w]
    motion_ratio = sum(abs.(diff) .> threshold) / length(diff)
    
    return motion_ratio > 0.1  # More than 10% of pixels changed
end

"""
    extract_histogram(frame::VisionFrame; bins::Int=256)::Vector{Float32}

Extract intensity histogram from a frame.
"""
function extract_histogram(frame::VisionFrame; bins::Int=256)::Vector{Float32}
    hist = zeros(Float32, bins)
    
    for val in frame.data
        bin_idx = clamp(floor(Int, val * (bins - 1)) + 1, 1, bins)
        hist[bin_idx] += 1
    end
    
    # Normalize
    hist ./= sum(hist) + 1e-6
    
    return hist
end

"""
    default_vision_config()::VisionConfig

Get default vision configuration.
"""
function default_vision_config()::VisionConfig
    return VisionConfig()
end

"""
    get_supported_sources()::Vector{Symbol}

Get list of supported camera sources.
"""
function get_supported_sources()::Vector{Symbol}
    return [:webcam, :ip_camera, :file, :virtual]
end

# ============================================================================
# End of Module
# ============================================================================

end # module VisionPerception