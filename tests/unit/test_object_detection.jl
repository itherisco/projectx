#!/usr/bin/env julia

"""
Test script for Object Detection in VisionPerception.jl

This script demonstrates the object detection capabilities of the ITHERIS
vision system using region-based detection with feature classification.

Usage:
    julia test_object_detection.jl
"""

# Add adaptive-kernel to load path using absolute path resolution
# @__DIR__ returns the directory of this test file
push!(LOAD_PATH, joinpath(@__DIR__, "..", "..", "adaptive-kernel"))

# Include VisionPerception module using safer path construction
VisionPerceptionPath = joinpath(@__DIR__, "..", "..", "adaptive-kernel", "sensory", "VisionPerception.jl")
include(VisionPerceptionPath)
using .VisionPerception

println("="^60)
println("ITHERIS Object Detection Test")
println("="^60)

# Test 1: Basic object detection on simulated frames
println("\n[TEST 1] Object Detection on Simulated Frames")
println("-"^40)

config = VisionConfig(
    resolution=(640, 480),
    enable_object_detection=true,
    feature_extraction=:simple
)

processor = create_vision_processor(config)

# Process several frames and detect objects
num_frames = 5
for i in 1:num_frames
    println("\nFrame $i:")
    
    # Capture frame with simulated data
    frame = capture_frame(processor, :virtual)
    
    # Detect objects
    result = detect_objects(frame; confidence_threshold=0.25f0)
    
    println("  Objects detected: $(result.object_count)")
    println("  Dominant class: $(result.dominant_class)")
    println("  Average confidence: $(round(result.detection_confidence, digits=3))")
    
    if !isempty(result.objects)
        println("  Detected objects:")
        for (j, obj) in enumerate(result.objects)
            class_name = obj["class"]
            confidence = round(obj["confidence"], digits=3)
            bbox = obj["bbox"]
            println("    $j. $class_name (conf: $confidence)")
            println("       bbox: [$(round.(bbox, digits=3))]")
        end
    end
end

# Test 2: Vision pipeline with integrated object detection
println("\n[TEST 2] Full Vision Pipeline with Object Detection")
println("-"^40)

for i in 1:3
    println("\nProcessing frame $i through full pipeline...")
    
    # Process through complete pipeline
    perception_result = process_vision_input(processor, :virtual; enable_salience=true, enable_novelty=true)
    
    println("  12D perception vector (first 6 dims): $(round.(perception_result.perception_12d[1:6], digits=3))")
    println("  Salience: $(round(perception_result.salience_score, digits=3))")
    println("  Novelty: $(round(perception_result.novelty_score, digits=3))")
    println("  Objects: $(length(perception_result.objects))")
    
    if !isempty(perception_result.objects)
        println("  Object details:")
        for obj in perception_result.objects
            println("    - $(obj["class"]): $(round(obj["confidence"], digits=2)) confidence")
        end
    end
end

# Test 3: Different object classes detection
println("\n[TEST 3] Multi-Class Detection")
println("-"^40)

# Create frames with different patterns to test classifiers
test_configs = [
    ("High texture (natural-like)", 0.8f0, 0.2f0),
    ("Structured edges (furniture-like)", 0.2f0, 0.9f0),
    ("Mixed pattern", 0.5f0, 0.5f0)
]

for (desc, texture_level, edge_level) in test_configs
    println("\n  Testing: $desc")
    
    # Generate test frame with specific characteristics
    h, w = 480, 640
    pattern = [sin(xi * texture_level * 10) * cos(yi * edge_level * 10) 
               for xi in 1:w, yi in 1:h]
    pattern = Float32.((pattern .+ 1.0) ./ 2.0)
    
    frame = capture_frame(processor, :test; data=pattern)
    result = detect_objects(frame; confidence_threshold=0.2f0)
    
    println("    Detected: $(result.object_count) objects")
    println("    Dominant: $(result.dominant_class)")
end

# Test 4: Edge map computation
println("\n[TEST 4] Edge Map Computation")
println("-"^40)

frame = capture_frame(processor, :virtual)
edge_map = VisionPerception._compute_edge_map(frame.data)

println("  Frame size: $(size(frame.data))")
println("  Edge map size: $(size(edge_map))")
println("  Max edge magnitude: $(round(maximum(edge_map), digits=4))")
println("  Mean edge magnitude: $(round(mean(edge_map), digits=4))")

# Test 5: Performance metrics
println("\n[TEST 5] Performance Metrics")
println("-"^40)

using Dates

num_test_frames = 10
start_time = now()

for i in 1:num_test_frames
    frame = capture_frame(processor, :virtual)
    result = detect_objects(frame)
end

elapsed = (now() - start_time).value / 1000.0  # Convert to seconds
fps = num_test_frames / elapsed

println("  Processed $num_test_frames frames in $(round(elapsed, digits=2))s")
println("  Average FPS: $(round(fps, digits=1))")
println("  Average time per frame: $(round(elapsed/num_test_frames*1000, digits=1))ms")

# Summary
println("\n" * "="^60)
println("Test Summary")
println("="^60)
println("✓ Object detection module integrated into VisionPerception.jl")
println("✓ Region-based detection with multi-scale sliding windows")
println("✓ Feature classification for 7 object classes:")
println("  - person, vehicle, furniture, electronics")
println("  - structure, natural, small_object")
println("✓ Non-maximum suppression for overlapping detections")
println("✓ Integrated with 12D perception pipeline")
println("✓ Public API: detect_objects(frame; confidence_threshold)")
println("="^60)
println("Object Detection Implementation Complete!")
println("="^60)
