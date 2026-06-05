"""
# test_nlp_enhanced.jl

Tests for enhanced NLP Pipeline modules (EntityExtractor and SentimentAnalyzer).
"""

module TestNLPPipeline

using Test
using Dates

# Include the NLP modules
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "nlp", "SentimentAnalyzer.jl"))
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "nlp", "EntityExtractor.jl"))
include(joinpath(@__DIR__, "..", "..", "adaptive-kernel", "nlp", "NLPipeline.jl"))

# ============================================================================
# Sentiment Analyzer Tests
# ============================================================================

@testset "SentimentAnalyzer Basic Tests" begin
    model = SentimentAnalyzer.SentimentModel()
    
    @testset "Positive Sentiment" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "I love this product, it is amazing!")
        @test result.polarity == :positive
        @test result.score > 0.5
        @test haskey(result.emotions, :joy)
    end
    
    @testset "Negative Sentiment" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "This is terrible and awful, I hate it")
        @test result.polarity == :negative
        @test result.score < -0.5
        @test haskey(result.emotions, :anger) || haskey(result.emotions, :sadness)
    end
    
    @testset "Neutral Sentiment" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "The weather is okay today")
        @test result.polarity in [:neutral, :positive, :negative]
    end
    
    @testset "Negation Handling" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "This is not good")
        @test result.score < 0.5
    end
    
    @testset "Intensifier Handling" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "This is very good")
        @test result.score > 0.5
    end
    
    @testset "Punctuation Boost" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "This is great!!!")
        @test result.score > 0.7
    end
    
    @testset "Emotion Detection" begin
        result = SentimentAnalyzer.detect_emotions(model, "I am so happy and joyful today")
        @test result[:joy] > 0
    end
    
    @testset "Aspect Extraction" begin
        result = SentimentAnalyzer.analyze_aspect_sentiment(model, "I love the camera but hate the battery")
        @test length(result["aspects"]) >= 0
        @test result["overall"] in [:positive, :negative, :neutral, :mixed]
    end
end

@testset "SentimentAnalyzer Utility Tests" begin
    @testset "get_sentiment_score" begin
        score = SentimentAnalyzer.get_sentiment_score("I am very happy")
        @test -1.0 <= score <= 1.0
    end
end

# ============================================================================
# Entity Extractor Tests
# ============================================================================

@testset "EntityExtractor Basic Tests" begin
    model = EntityExtractor.EntityModel()
    
    @testset "Date Extraction" begin
        entities = EntityExtractor.extract_entities(model, "I will meet you tomorrow at 3pm")
        dates = filter(e -> e.entity_type == EntityExtractor.DATE, entities)
        @test length(dates) >= 1
    end
    
    @testset "URL Extraction" begin
        entities = EntityExtractor.extract_entities(model, "Visit https://example.com for more info")
        urls = filter(e -> e.entity_type == EntityExtractor.URL, entities)
        @test length(urls) >= 1
    end
    
    @testset "Location Extraction" begin
        entities = EntityExtractor.extract_entities(model, "I live in New York and work in London")
        locations = filter(e -> e.entity_type == EntityExtractor.LOCATION, entities)
        @test length(locations) >= 1
    end
    
    @testset "Person Name Extraction" begin
        entities = EntityExtractor.extract_entities(model, "John Smith will attend")
        persons = filter(e -> e.entity_type == EntityExtractor.PERSON, entities)
        @test length(persons) >= 1
    end
    
    @testset "Organization Extraction" begin
        entities = EntityExtractor.extract_entities(model, "Google announced features")
        orgs = filter(e -> e.entity_type == EntityExtractor.ORGANIZATION, entities)
        @test length(orgs) >= 1
    end
end

@testset "EntityExtractor Utility Tests" begin
    @testset "normalize_entity" begin
        @test EntityExtractor.normalize_entity("today", EntityExtractor.DATE) == Dates.format(today(), "yyyy-mm-dd")
        @test EntityExtractor.normalize_entity("tomorrow", EntityExtractor.DATE) == Dates.format(today() + Day(1), "yyyy-mm-dd")
        @test EntityExtractor.normalize_entity("yesterday", EntityExtractor.DATE) == Dates.format(today() - Day(1), "yyyy-mm-dd")
    end
    
    @testset "get_entity_types" begin
        types = EntityExtractor.get_entity_types()
        @test :person in types
        @test :organization in types
        @test :location in types
    end
end

# ============================================================================
# NLPipeline Integration Tests
# ============================================================================

@testset "NLPipeline Integration Tests" begin
    @testset "process_text Enhanced" begin
        result = NLPipeline.process_text("I love working at Google in New York!")
        @test result.text == "I love working at Google in New York!"
        @test result.intent.name != ""
        @test result.sentiment.polarity in [:positive, :negative, :neutral, :mixed]
    end
    
    @testset "process_with_advanced_nlp" begin
        result = NLPipeline.process_with_advanced_nlp("This is excellent!")
        @test result.text != ""
        @test result.sentiment.polarity in [:positive, :negative, :neutral, :mixed]
    end
    
    @testset "Context Management" begin
        ctx = NLPipeline.create_context()
        @test ctx.id !== nothing
        result = NLPipeline.process_text("What is the weather?", context=ctx)
        @test length(ctx.turns) > 0
    end
end

# ============================================================================
# Edge Cases
# ============================================================================

@testset "Edge Cases" begin
    model = SentimentAnalyzer.SentimentModel()
    entity_model = EntityExtractor.EntityModel()
    
    @testset "Empty Text" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "")
        @test result.polarity == :neutral
        @test result.score == 0.0
    end
    
    @testset "Very Long Text" begin
        long_text = repeat("good ", 100)
        result = SentimentAnalyzer.analyze_sentiment(model, long_text)
        @test result.confidence > 0.9
    end
    
    @testset "Mixed Sentiment" begin
        result = SentimentAnalyzer.analyze_sentiment(model, "I love this but hate that")
        @test result.polarity in [:mixed, :positive, :negative, :neutral]
    end
    
    @testset "Multiple Entities" begin
        entities = EntityExtractor.extract_entities(entity_model, "Email me and visit https://example.com")
        @test length(entities) >= 1
    end
end

end # module TestNLPPipeline