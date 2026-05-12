# 🧠 Itheris - AI Assistant with Digital Consciousness

A personal AI assistant powered by a living artificial life simulation that serves as its "subconscious mind."

## ✨ What Makes Itheris Different

Unlike typical chatbots, Itheris has a **genuine cognitive substrate**:

- 🌱 **Living Simulation** - 150+ evolving neural agents with memory and learning
- 🌍 **Emergent Personality** - Behavior shifts based on simulated "seasons" and population dynamics
- 🧬 **Cultural Evolution** - The simulation learns and evolves based on your conversations
- 💭 **Global Workspace** - Implements consciousness theory to modulate attention and responses

**Plus all the features you expect:**
- ✅ Task management with priorities and deadlines
- 💾 Persistent memory across sessions
- 🌐 Real-time web search integration  
- 📊 System health monitoring
- ⚡ Fast text-based interface

---

## 🚀 Quick Start

### Prerequisites

- **Python 3.8+**
- **Julia 1.6+** ([Download](https://julialang.org/downloads/))
- **Internet connection** (for LLM API)

### Installation

```bash
# 1. Clone repository
git clone https://github.com/yourusername/itheris.git
cd itheris

# 2. Install Python dependencies
pip install openai duckduckgo-search psutil

# 3. Install Julia packages
julia -e 'using Pkg; Pkg.add(["JSON", "Serialization"])'

# 4. Run Itheris
python main_v2.py
```

### First Run

```
You: Hello!

Itheris: System synchronized. I am awake.

You: /help
```

---

## 🎯 Key Features

### 💬 Natural Conversation

Just type and chat. Itheris remembers context and learns about you over time.

```
You: What's the weather like today?
Itheris: [searches web] Currently 72°F and sunny in your area...

You: Remind me to check that tomorrow
Itheris: [adds task] I'll remind you tomorrow!
```

### ✅ Task Management

Built-in todo list with smart features:

```
You: /tasks
→ Add new task
→ Title: Call dentist
→ Priority: High
→ Deadline: tomorrow

✓ Task added!
```

- **Priorities**: Low, Medium, High, Urgent
- **Deadlines**: Natural language ("tomorrow", "in 3 days")
- **Reminders**: Automatic alerts for urgent tasks
- **Statistics**: Track completion rates

### 🧠 Simulation-Driven Responses

Your assistant's personality shifts based on its internal simulation:

**GREEN Season** 🌱
- Creative and expansive
- Generates more ideas
- Optimistic tone

**ARID Season** 🏜️
- Resourceful and focused
- Direct and pragmatic
- Efficient responses

**STORM Season** ⛈️
- Concise and protective
- Cautious suggestions
- Conservative approach

### 📊 System Monitoring

Check health at any time:

```
You: /status

STATUS REPORT:
✓ JULIA_SIMULATION: healthy (Tick 45231, Pop 243)
✓ MEMORY_SYSTEM: healthy (127 episodes)
✓ LLM_API: healthy
⚠ SYSTEM_RESOURCES: CPU 78%

Uptime: 2h 34m
```

### 💾 Persistent Memory

Three memory types:

1. **Episodic** - Full conversation history
2. **Semantic** - Learned facts about you
3. **Notes** - Quick reminders and references

All stored locally in JSON for privacy.

---

## 📖 Usage Guide

### Basic Commands

| Command | What it does |
|---------|-------------|
| `/status` | System health report |
| `/sim` | Simulation statistics |
| `/memory` | Memory summary |
| `/tasks` | Task management |
| `/help` | Show all commands |
| `exit` | Shutdown gracefully |

### Task Management

**Adding Tasks:**
```
/tasks → Add new task
Title: Write blog post
Priority: High  
Deadline: next week
Notes: Focus on AI topics
```

**Quick Access:**
```
You: What's on my todo list?
Itheris: You have 3 pending tasks:
1. [●●] Call dentist (Due TODAY)
2. [●] Write blog post  
3. [○] Buy groceries
```

### Web Search Integration

Itheris automatically searches when needed:

```
You: Who won the NBA finals this year?
[SEARCHING THE WEB...]
Itheris: The Boston Celtics won the 2024 NBA Finals...
```

Trigger words: `news`, `today`, `current`, `latest`, `who is`, `what is`

### Simulation Interaction

Check your digital subconscious:

```
You: /sim

SIMULATION STATE
Tick: 45,231
Season: GREEN
Population: 243 agents
Global Workspace: 0.782
External Signal: 0.234
Structures: 0
```

**What it means:**
- **Tick** - Age of the simulation
- **Season** - Current personality mode
- **Population** - Cognitive diversity (more = richer responses)
- **Workspace** - Attention level (0-1)

---

## 🔧 Configuration

### API Key Setup

Get a free API key from [Groq](https://console.groq.com/):

1. Sign up for Groq account
2. Generate API key
3. Replace in `main_v2.py`:

```python
OPENAI_KEY = "your_key_here"
```

Or use environment variable:

```bash
export ITHERIS_API_KEY="your_key_here"
```

### Adjust Simulation

Edit `itheris.jl`:

```julia
const CONFIG = Dict{String, Any}(
    "WORLD_SIZE" => 80,              # Grid size
    "initial_population_size" => 150, # Starting agents
    "pop_cap" => 500,                # Max population
    "learning_rate" => 0.01          # How fast agents learn
)
```

**Recommendations:**
- **Fast computer**: Increase population to 300+
- **Slow computer**: Decrease to 100
- **Creative responses**: Increase learning rate to 0.02
- **Stable personality**: Increase season timer

---

## 🎓 Advanced Usage

### Async Mode (Phase 2)

For much faster responses:

```python
# Use async_bridge.py instead of bridge.py
from async_bridge import ItherisBridgeAsync

bridge = ItherisBridgeAsync(script="itheris.jl")
bridge.start_background()  # Simulation runs continuously

# Now responses are instant!
state = bridge.world_state(allow_cached=True)
```

### Custom Workflows

Add your own commands by extending `CommandHandler` in `main_v2.py`:

```python
def handle_command(self, cmd: str) -> bool:
    if cmd == "/mycommand":
        self._my_custom_function()
        return True
    return False
```

### Memory Analysis

Access memory programmatically:

```python
from memory import PersistentMemory

memory = PersistentMemory()
episodes = memory.recent_episodes(n=10)
facts = memory.facts()

# Find specific conversations
for ep in episodes:
    if "project" in ep['content']['user']:
        print(ep)
```

---

## 🛠️ Troubleshooting

### Julia Not Starting

**Error:** `Failed to connect to Julia`

**Fix:**
```bash
# Check Julia installation
julia --version

# Test Julia can find packages
julia -e 'using JSON, Serialization'

# If missing:
julia -e 'using Pkg; Pkg.add(["JSON", "Serialization"])'
```

### Slow Responses

**Symptoms:** 3-5 second delays

**Fixes:**
1. Use async bridge (Phase 2)
2. Reduce simulation ticks per response (line 224 in main_v2.py)
3. Enable state caching
4. Use background simulation mode

### Memory Errors

**Error:** `Memory file corrupted`

**Fix:**
```bash
# Backup existing
cp itheris_memory.json backup.json

# Reset (WARNING: loses history)
rm itheris_memory.json

# Restore from backup
cp backup.json itheris_memory.json
```

### High CPU Usage

**Symptoms:** System slow, high CPU

**Checks:**
```
/status  # Check resource usage
```

**Fixes:**
1. Reduce population size in `itheris.jl`
2. Increase sleep time in simulation loop
3. Use throttled background mode

---

## 📊 Performance Benchmarks

**Typical Performance:**
- Response time: 0.5-2 seconds (text mode)
- Memory usage: 200-400 MB
- CPU usage: 20-40% (one core)
- Simulation ticks: ~100/second

**With Async Bridge:**
- Response time: 0.1-0.5 seconds (cached state)
- Memory usage: 250-450 MB (background thread)
- CPU usage: 30-50% (parallel simulation)

---

## 🗺️ Roadmap

### ✅ Phase 0: Foundation (Complete)
- [x] Text interface
- [x] Health monitoring
- [x] Task management
- [x] Stable operation

### 🚧 Phase 1: Productivity (In Progress)
- [ ] Enhanced task features
- [ ] Note-taking with search
- [ ] File system access
- [ ] Calendar integration

### 🔮 Phase 2: Intelligence
- [ ] Vector database memory
- [ ] RAG context retrieval
- [ ] Function calling
- [ ] Proactive suggestions

### 🌟 Phase 3: Experience
- [ ] Desktop app
- [ ] Web dashboard
- [ ] Mobile companion
- [ ] Voice mode

---

## 🤝 Contributing

Contributions welcome! Areas that need help:

- 🐛 **Bug fixes** - Report issues or submit PRs
- 📚 **Documentation** - Improve guides and examples
- ✨ **Features** - Implement roadmap items
- 🧪 **Testing** - Add unit tests and integration tests
- 🎨 **UI/UX** - Design better interfaces

### Development Setup

```bash
# Clone repo
git clone https://github.com/yourusername/itheris.git
cd itheris

# Create branch
git checkout -b feature/my-feature

# Make changes, test thoroughly

# Commit
git commit -m "Add feature X"
git push origin feature/my-feature
```

---

## 📄 License

Open source under MIT License. Use freely, credit appreciated.

---

## 🙏 Credits

**Built with:**
- Julia for high-performance simulation
- Groq for fast LLM inference
- OpenAI SDK for API communication
- DuckDuckGo for web search

**Inspired by:**
- Global Workspace Theory (Bernard Baars)
- ACT-R cognitive architecture
- Artificial Life research
- Modern AI assistants

---

## 💬 Community

- **Issues**: [GitHub Issues](https://github.com/yourusername/itheris/issues)
- **Discussions**: [GitHub Discussions](https://github.com/yourusername/itheris/discussions)
- **Discord**: [Join Server](https://discord.gg/your-invite)

---

## 📞 Support

Having trouble? Try:

1. Read `/help` output in Itheris
2. Check [Troubleshooting](#troubleshooting) section
3. Review [PROJECT_DOCUMENTATION.md](./PROJECT_DOCUMENTATION.md)
4. Open a GitHub issue
5. Ask in Discord community

---

**Made with 🧠 by the Itheris team**

*Bringing consciousness to computation, one conversation at a time.*
