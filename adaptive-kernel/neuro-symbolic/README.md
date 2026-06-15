# Neuro-Symbolic Integration Module

This module provides the neural-symbolic bridge for ProjectX Jarvis, enabling seamless translation between continuous neural outputs and discrete symbolic reasoning.

## Architecture

```
┌────────────────────────────────────────────────────────────┐
│              NEURO-SYMBOLIC BRIDGE MODULES                  │
├────────────────────────────────────────────────────────────┤
│                                                              │
│   NeuralSymbolicTranslator.jl                                │
│   ├── NeuralSymbolicBridge - Bidirectional translation       │
│   ├── translate_neural_to_symbolic() - Logits → Assertions    │
│   ├── translate_symbolic_to_neural() - Conclusions → Bias    │
│   └── NeuroSymbolicUncertainty - Uncertainty fusion            │
│                                                              │
│   PerceptionPipeline.jl                                      │
│   ├── PerceptualProcessor - Multi-modal sensor fusion        │
│   ├── VisualProcessor - Image feature extraction             │
│   ├── AudioProcessor - Audio spectrogram/MFCC                │
│   └── TextProcessor - NLP embedding analysis                 │
│                                                              │
│   NeuralPatternAnalyzer.jl                                   │
│   ├── extract_rules_from_neural_patterns() - Rule discovery    │
│   ├── generate_safety_rules_from_vetoes() - Safety rules      │
│   └── extract_facts() - State → Symbolic facts               │
│                                                              │
│   SymbolicNeuralBridge.jl                                    │
│   ├── apply_symbolic_constraints!() - Rules → Neural bias    │
│   ├── compute_symbolic_priors() - Ontology → Neural priors   │
│   └── symbolic_attention_guided() - Attention modulation       │
│                                                              │
│   NeuroSymbolicTrainer.jl                                    │
│   ├── JointTrainer - Co-training coordinator                 │
│   ├── NeuroSymbolicConsistencyLoss - Alignment loss           │
│   └── train_joint_step!() - Joint training step              │
│                                                              │
└────────────────────────────────────────────────────────────┘
```

## Usage

### Basic Integration

```julia
using .NeuroSymbolicIntegration

# Initialize at runtime boot
rt_state.neuro_symbolic_system = NeuroSymbolicSystem()
initialize!(rt_state.neuro_symbolic_system)

# Translate neural outputs to symbolic assertions
logits = Float32[0.1, 0.8, 0.3, 0.5, 0.2]
attention = Float32[1.0, 1.0, 1.0, 1.0, 1.0]
assertions = process_neural_output!(rt_state.neuro_symbolic_system, logits, attention)

# Apply symbolic constraints to neural inference
rules = [Rule(:forbidden, Symbol[:rm_rf, :delete_all], 0.95, 0.0)]
brain_core = apply_symbolic_to_neural!(rt_state.neuro_symbolic_system, brain_core, rules)
```

### Joint Training

```julia
# After each experience
train_step!(rt_state.neuro_symbolic_system, rt_state.brain, experience_dict, rt_state.knowledge_base)
```

## Key Components

### NeuralSymbolicBridge
- Converts neural logits to symbolic assertions with confidence propagation
- Uses top-k selection with configurable threshold
- Implements attention-weighted confidence modulation

### PerceptionPipeline
- Multi-modal sensor fusion (visual, audio, text, system)
- Feature extraction with salience scoring
- Cross-modal attention weighting

### NeuralPatternAnalyzer
- Discovers recurring patterns in neural outputs
- Generates symbolic rules from action sequences
- Extracts safety rules from veto history

### SymbolicNeuralBridge
- Injects symbolic constraints as neural biases
- Modulates attention based on symbolic focus
- Updates neural priors from symbolic conclusions

### NeuroSymbolicTrainer
- Joint optimization of neural and symbolic components
- Consistency loss for pathway alignment
- Periodic synchronization of knowledge

## Integration Points

The module integrates with:
- **CognitiveRuntime** - Added to RuntimeState for state management
- **Brain.jl** - Constraint injection into policy network
- **CausalEngine.jl** - Fact generation from perceptions
- **KnowledgeBase.jl** - Rule storage and retrieval

## Testing

Run tests with:
```bash
julia --project=. tests/unit/test_neurosymbolic.jl
```

Or use the project's test runner:
```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```