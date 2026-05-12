# Itheris AI Assistant - Complete Documentation

## 🚀 Quick Start

### Installation

```bash
# 1. Install Python dependencies
pip install openai duckduckgo-search psutil

# 2. Install Julia (if not already installed)
# Download from https://julialang.org/downloads/

# 3. Install Julia packages
julia -e 'using Pkg; Pkg.add(["JSON", "Serialization"])'

# 4. Set up project structure
project/
├── main_v2.py          # Main entry point
├── chat_mode.py        # Text interface
├── health.py           # Health monitoring
├── tasks.py            # Task management
├── bridge.py           # Julia bridge (original)
├── async_bridge.py     # Async bridge (Phase 2)
├── memory.py           # Memory system
├── itheris.jl          # Julia simulation
└── README.md
```

### Running Itheris

```bash
# Text mode (recommended)
python main_v2.py --mode text

# With background simulation (Phase 2)
python main_v2.py --mode text --async
```

### First Steps

1. **Check system status**: Type `/status`
2. **Add your first task**: Type `/tasks` then select "Add new task"
3. **Chat naturally**: Just type your message
4. **View simulation**: Type `/sim` to see your digital subconscious

---

## 📁 File Structure

### Core Files

#### `main_v2.py` - Main Application
- Entry point for the system
- Orchestrates all components
- Handles conversation loop
- Integrates LLM, simulation, memory, and tasks

**Key Functions:**
- `run_assistant()` - Main loop
- `get_llm_response()` - Generate AI responses
- `web_search()` - Real-time information retrieval

#### `chat_mode.py` - Text Interface
- Clean text-based UI
- Command handling
- Input/output formatting
- Progress indicators

**Key Classes:**
- `ChatMode` - Main interface class
- `ProgressIndicator` - Loading animations

**Usage:**
```python
from chat_mode import ChatMode

chat = ChatMode()
chat.display_welcome()
user_input = chat.get_input()
chat.print_assistant("Response here")
```

#### `health.py` - System Monitoring
- Component health tracking
- Resource monitoring (CPU, memory, disk)
- Status reporting
- Error/warning counting

**Key Classes:**
- `HealthMonitor` - Main health tracker
- `ComponentHealth` - Individual component status

**Usage:**
```python
from health import HealthMonitor

health = HealthMonitor()
health.check_all(julia_bridge=bridge, memory=memory, client=client)
print(health.format_status_report())
```

#### `tasks.py` - Task Management
- Todo list with priorities
- Deadline tracking
- Task filtering and sorting
- Statistics

**Key Classes:**
- `TaskManager` - Main task handler
- `Task` - Individual task data
- `Priority` - Priority enum (LOW, MEDIUM, HIGH, URGENT)

**Usage:**
```python
from tasks import TaskManager, Priority

tasks = TaskManager()
task = tasks.add_task("Call dentist", Priority.HIGH, "today")
urgent = tasks.get_urgent_tasks()
```

#### `memory.py` - Persistent Memory
- Episodic memory (conversations)
- Semantic memory (facts)
- Notes storage
- JSON persistence

**Key Classes:**
- `PersistentMemory` - Memory manager

**Usage:**
```python
from memory import PersistentMemory

memory = PersistentMemory()
memory.add_episode({"user": "...", "assistant": "..."})
recent = memory.recent_episodes(n=5)
```

#### `bridge.py` - Julia Bridge (Original)
- Synchronous communication with Julia
- Blocking I/O
- Simple, reliable

**Key Classes:**
- `ItherisJulia` - Julia process manager
- `ItherisBridge` - High-level bridge interface

#### `async_bridge.py` - Async Bridge (Phase 2)
- Non-blocking communication
- State caching
- Background simulation
- Much faster responses

**Key Classes:**
- `AsyncJuliaBridge` - Async bridge
- `BackgroundSimulation` - Continuous simulation
- `ItherisBridgeAsync` - Sync-compatible wrapper

**Usage:**
```python
from async_bridge import ItherisBridgeAsync

bridge = ItherisBridgeAsync(script="itheris.jl")
bridge.start_background()  # Runs simulation continuously

# Fast - uses cached state
state = bridge.world_state(allow_cached=True)
```

#### `itheris.jl` - Julia Simulation
- Artificial life simulation
- Neural agents with learning
- Global workspace theory
- Seasonal dynamics
- Population evolution

**Key Components:**
- `Agent` struct - Neural agent with brain, memory, salience
- `Environment` struct - World state, food, structures
- `neural_step!()` - Agent cognition
- `update_env!()` - World dynamics
- `ItherisBridge` module - Communication layer

---

## 🎯 Commands Reference

### Chat Commands

| Command | Description |
|---------|-------------|
| `/status` | Show full system health report |
| `/sim` | Display simulation statistics |
| `/memory` | Show memory summary |
| `/tasks` | Open task management menu |
| `/help` | Show command list |
| `exit`, `quit`, `shutdown` | Exit Itheris |

### Task Commands (within `/tasks` menu)

1. **List all tasks** - View pending tasks
2. **Add new task** - Create new todo
3. **Complete task** - Mark task as done
4. **Delete task** - Remove task
5. **Show urgent tasks** - View high-priority/overdue
6. **Back to chat** - Return to conversation

---

## 🧠 How It Works

### Architecture Overview

```
User Input
    ↓
Chat Mode (UI)
    ↓
Command Handler ← → Task Manager
    ↓                     ↓
Main Loop ←──────────→ Memory
    ↓                     ↓
LLM API ←───────────→ Health Monitor
    ↓                     ↓
Response ←──────────→ Julia Bridge
                          ↓
                    Simulation (Julia)
```

### Conversation Flow

1. **User types message** → `chat.get_input()`
2. **Check for commands** → `/status`, `/tasks`, etc.
3. **Inject signal to simulation** → `bridge.inject_signal()`
4. **Get simulation state** → `bridge.world_state()`
5. **Retrieve memory context** → `memory.recent_episodes()`
6. **Generate LLM response** → `get_llm_response()`
7. **Check for web search needs** → `web_search()` if needed
8. **Display response** → `chat.print_assistant()`
9. **Save to memory** → `memory.add_episode()`

### Simulation Integration

The Julia simulation provides a "cognitive substrate" that influences responses:

**Season → Personality**
- `GREEN` - Creative, expansive, optimistic
- `ARID` - Resourceful, focused, pragmatic  
- `STORM` - Concise, protective, cautious

**Global Workspace → Focus Level**
- High (>0.8) - Deep focus, detailed responses
- Medium (0.6-0.8) - Balanced
- Low (<0.6) - Quick, scattered responses

**Population → Cognitive Diversity**
- Large population (>200) - Rich, varied responses
- Small population (<50) - Simple, direct responses

### Memory System

**Three Types:**

1. **Episodic** - Conversation history
   - Stores full user/assistant exchanges
   - Includes simulation context
   - Used for continuity

2. **Semantic** - Learned facts
   - Confidence-weighted statements
   - Can be updated/corrected
   - Accumulates knowledge

3. **Notes** - User-created reminders
   - Free-form text
   - Timestamped
   - Quick reference

---

## ⚙️ Configuration

### Environment Variables

```bash
# Optional: Set API key via environment
export ITHERIS_API_KEY="your_groq_api_key"
```

### Config Files

#### `itheris_config.json` (optional)
```json
{
  "simulation": {
    "ticks_per_interaction": 50,
    "background_enabled": false
  },
  "llm": {
    "model": "llama-3.3-70b-versatile",
    "temperature": 0.7,
    "max_tokens": 1000
  },
  "memory": {
    "max_episodes": 1000,
    "summary_interval": 100
  },
  "tasks": {
    "reminder_threshold_hours": 24
  }
}
```

### Julia Configuration

Edit `itheris.jl` CONFIG dict:

```julia
const CONFIG = Dict{String, Any}(
    "WORLD_SIZE" => 80,              # Simulation grid size
    "initial_population_size" => 150, # Starting agents
    "pop_cap" => 500,                # Max population
    "mutation_rate" => 0.02,         # Evolution rate
    "learning_rate" => 0.01,         # Neural learning
    "save_interval" => 1000          # Checkpoint frequency
)
```

---

## 🔧 Troubleshooting

### Common Issues

#### Julia Won't Start

**Symptoms:** `[ERROR] Failed to connect to Julia`

**Solutions:**
1. Check Julia is installed: `julia --version`
2. Verify `itheris.jl` exists in same directory
3. Check Julia packages: `julia -e 'using JSON, Serialization'`
4. Look at Julia error output for details

#### Simulation Runs Slow

**Symptoms:** Long delays between responses

**Solutions:**
1. Use async bridge (Phase 2): `async_bridge.py`
2. Reduce population size in Julia config
3. Reduce `ticks_per_interaction` in main.py (line 224)
4. Enable state caching: `world_state(allow_cached=True)`

#### Memory File Corrupted

**Symptoms:** `[ERROR] Could not load memory`

**Solutions:**
1. Backup: `cp itheris_memory.json itheris_memory.json.bak`
2. Reset: `rm itheris_memory.json` (fresh start)
3. Manual fix: Open JSON and fix syntax errors

#### Task File Corrupted

**Symptoms:** Tasks don't load

**Solutions:**
1. Backup: `cp itheris_tasks.json itheris_tasks.json.bak`
2. Reset: `rm itheris_tasks.json`
3. Recover from backup if available

#### High CPU Usage

**Symptoms:** System sluggish, fan noise

**Solutions:**
1. Check `/status` for resource usage
2. Reduce simulation frequency
3. Use background mode with lower tick rate
4. Restart simulation: exit and relaunch

### Debug Mode

Enable verbose logging:

```python
# In main_v2.py, add at top:
import logging
logging.basicConfig(level=logging.DEBUG)
```

This will show all bridge communication and internal state.

---

## 📊 Performance Tips

### For Fast Responses

1. **Use async bridge** - 10x faster than sync
2. **Enable state caching** - Reduces I/O
3. **Lower simulation frequency** - 10-20 ticks instead of 50
4. **Run simulation in background** - Decouples from chat

### For Rich Simulation

1. **Increase population** - More cognitive diversity
2. **Higher learning rate** - Faster adaptation
3. **More ticks per interaction** - Deeper processing
4. **Longer seasonal cycles** - Stable personality periods

### For Low Resource Usage

1. **Smaller world size** (40 instead of 80)
2. **Lower population cap** (200 instead of 500)
3. **Disable background simulation**
4. **Checkpoint less frequently**

---

## 🔐 Security Notes

### API Keys

- **Never commit keys to git**
- Use environment variables
- Rotate keys regularly
- Monitor usage on Groq dashboard

### File Permissions

```bash
# Protect sensitive files
chmod 600 itheris_memory.json
chmod 600 itheris_tasks.json
```

### Privacy

- All data stored locally by default
- Memory/tasks in plain JSON (consider encryption)
- LLM API calls send conversation context
- No telemetry or tracking

---

## 🚀 Next Steps

### Phase 0 Complete ✓
- [x] Text interface
- [x] Health monitoring
- [x] Task management
- [x] Stable operation

### Phase 1 Goals
- [ ] Enhanced task features (recurring, categories)
- [ ] Note-taking with search
- [ ] Quick facts database
- [ ] File system access

### Phase 2 Goals
- [ ] Async architecture (started with async_bridge.py)
- [ ] Vector database for memory (ChromaDB, Pinecone)
- [ ] RAG for context retrieval
- [ ] Function calling framework

### Phase 3 Goals
- [ ] Desktop app (Electron/Tauri)
- [ ] Web dashboard
- [ ] Mobile companion
- [ ] Response streaming

### Future Ideas
- Voice mode with wake word
- Calendar integration
- Email management
- Code assistant features
- Multi-user simulation spaces

---

## 🤝 Contributing

### Adding New Features

1. **Create feature branch**
   ```bash
   git checkout -b feature/my-feature
   ```

2. **Follow code style**
   - Type hints for functions
   - Docstrings for classes/functions
   - Error handling with try/except

3. **Test thoroughly**
   - Run for 10+ minutes
   - Try error cases
   - Check memory leaks

4. **Document changes**
   - Update this file
   - Add inline comments
   - Create examples

### Reporting Issues

Include:
- System info (OS, Python version, Julia version)
- Error messages (full traceback)
- Steps to reproduce
- `/status` output

---

## 📚 Additional Resources

### Learning Materials

**Global Workspace Theory:**
- Baars, B. J. (1988). A Cognitive Theory of Consciousness

**Artificial Life:**
- Langton, C. (1989). Artificial Life

**Neural Networks:**
- Goodfellow et al. (2016). Deep Learning

**LLM Integration:**
- Anthropic Prompt Engineering Guide
- OpenAI API Documentation

### External Tools

**Recommended:**
- [Ollama](https://ollama.ai) - Local LLM hosting
- [ChromaDB](https://www.trychroma.com/) - Vector database
- [LiteLLM](https://github.com/BerriAI/litellm) - Unified LLM API

---

## 📝 License

This project is open source. Use freely, credit appreciated.

---

## 🙏 Acknowledgments

- Built on Julia for high-performance simulation
- Uses Groq for fast LLM inference
- Inspired by cognitive architectures (ACT-R, SOAR, GWT)
- Thanks to the AI assistant community

---

**Last Updated:** December 2024
**Version:** 2.0 (Phase 0 Complete)
**Status:** Stable for personal use
