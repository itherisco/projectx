using Test

include("../../adaptive-kernel/src/startup_procedures.jl")
using .StartupProcedures

@testset "Provider Preflight Validation" begin
    original_profile = get(ENV, "ITHERIS_DEPLOYMENT_PROFILE", nothing)
    original_openai = get(ENV, "OPENAI_API_KEY", nothing)
    original_elevenlabs = get(ENV, "ELEVENLABS_API_KEY", nothing)

    try
        delete!(ENV, "OPENAI_API_KEY")
        delete!(ENV, "ELEVENLABS_API_KEY")

        @test StartupProcedures.validate_provider_configuration(; profile="dev") == true
        @test StartupProcedures.validate_provider_configuration(; profile="stage") == false
        @test StartupProcedures.validate_provider_configuration(; profile="prod") == false

        ENV["OPENAI_API_KEY"] = "test-openai"
        @test StartupProcedures.validate_provider_configuration(; profile="stage") == true
        @test StartupProcedures.validate_provider_configuration(; profile="prod") == false

        ENV["ELEVENLABS_API_KEY"] = "test-elevenlabs"
        @test StartupProcedures.validate_provider_configuration(; profile="prod") == true
    finally
        if original_profile === nothing
            delete!(ENV, "ITHERIS_DEPLOYMENT_PROFILE")
        else
            ENV["ITHERIS_DEPLOYMENT_PROFILE"] = original_profile
        end
        if original_openai === nothing
            delete!(ENV, "OPENAI_API_KEY")
        else
            ENV["OPENAI_API_KEY"] = original_openai
        end
        if original_elevenlabs === nothing
            delete!(ENV, "ELEVENLABS_API_KEY")
        else
            ENV["ELEVENLABS_API_KEY"] = original_elevenlabs
        end
    end
end
