"""
Perception Sensors — All sensor implementations for Itheris

This module exports all available sensor modules for the perception pipeline.
"""
module Sensors

using ..PerceptionStream

# Export all sensor modules
include("sensors/MQTTSensor.jl")
include("sensors/AudioSensor.jl")
include("sensors/CalendarSensor.jl")
include("sensors/SystemSensor.jl")

# Re-export sensor functions
export MQTTSensor, AudioSensor, CalendarSensor, SystemSensor

end # module Sensors