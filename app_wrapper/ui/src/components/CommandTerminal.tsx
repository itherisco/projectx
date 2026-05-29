import React, { useState, useRef, useEffect } from 'react';
import { Send, Terminal, Command, Cpu, Zap } from 'lucide-react';

interface CommandEntry {
  id: string;
  role: 'user' | 'itheris' | 'system' | 'kernel';
  content: string;
  timestamp: string;
  metadata?: {
    confidence?: number;
    action_type?: string;
  };
}

export const CommandTerminal: React.FC = () => {
  const [input, setInput] = useState('');
  const [history, setHistory] = useState<CommandEntry[]>([]);
  const [loading, setLoading] = useState(false);
  const historyEndRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    historyEndRef.current?.scrollIntoView({ behavior: 'smooth' });
  }, [history]);

  const executeCommand = async () => {
    if (!input.trim() || loading) return;

    const timestamp = new Date().toLocaleTimeString();
    
    // Add user message to history
    const userEntry: CommandEntry = {
      id: crypto.randomUUID(),
      role: 'user',
      content: input,
      timestamp,
    };
    setHistory(prev => [...prev, userEntry]);
    setInput('');
    setLoading(true);

    try {
      const response = await fetch('/api/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ command: input }),
      });
      
      const data = await response.json();
      
      const itherisEntry: CommandEntry = {
        id: crypto.randomUUID(),
        role: 'itheris',
        content: data.result || data.error || 'No response',
        timestamp: new Date().toLocaleTimeString(),
        metadata: {
          confidence: data.confidence || 0.85,
          action_type: data.action_type,
        },
      };
      setHistory(prev => [...prev, itherisEntry]);
    } catch (error) {
      const errorEntry: CommandEntry = {
        id: crypto.randomUUID(),
        role: 'system',
        content: `Error: ${error instanceof Error ? error.message : String(error)}`,
        timestamp: new Date().toLocaleTimeString(),
      };
      setHistory(prev => [...prev, errorEntry]);
    } finally {
      setLoading(false);
    }
  };

  const RoleAvatar = ({ role }: { role: CommandEntry['role'] }) => {
    const styles = {
      user: { icon: '>', color: 'text-cyan-400' },
      itheris: { icon: '🤖', color: 'text-green-400' },
      kernel: { icon: '⚡', color: 'text-yellow-400' },
      system: { icon: '⚠', color: 'text-red-400' },
    };
    return <span className={`${styles[role].color} font-bold mr-2`}>{styles[role].icon}</span>;
  };

  return (
    <div className="flex flex-col h-full bg-gray-900/50 text-green-400 font-mono">
      {/* Terminal Header */}
      <div className="flex items-center justify-between p-4 border-b border-cyan-500/20 bg-gray-900/70">
        <div className="flex items-center gap-2">
          <Terminal size={18} className="text-cyan-400" />
          <h2 className="font-bold text-cyan-400">COMMAND TERMINAL</h2>
        </div>
        <div className="flex items-center gap-3 text-xs">
          <div className="flex items-center gap-1">
            <div className="w-2 h-2 bg-green-400 rounded-full animate-pulse"></div>
            <span className="text-gray-400">Connected</span>
          </div>
          <Cpu className="w-4 h-4 text-blue-400" />
        </div>
      </div>
      
      {/* Command History */}
      <div className="flex-1 overflow-y-auto p-4 space-y-3">
        {history.length === 0 ? (
          <div className="flex items-center justify-center h-full text-gray-600">
            <div className="text-center space-y-2">
              <Command className="w-12 h-12 mx-auto opacity-20" />
              <p className="text-sm">Enter commands to interact with ITHERIS</p>
            </div>
          </div>
        ) : (
          history.map(entry => (
            <div key={entry.id} className="space-y-1 group">
              <div className="flex items-baseline gap-2">
                <RoleAvatar role={entry.role} />
                <span className="text-gray-500 text-xs">[{entry.timestamp}]</span>
                {entry.metadata?.confidence && (
                  <span className="text-xs text-cyan-500 ml-auto">
                    Confidence: {(entry.metadata.confidence * 100).toFixed(0)}%
                  </span>
                )}
              </div>
              <pre className="whitespace-pre-wrap text-sm pl-6 py-2 rounded bg-gray-950/50 border-l-2 border-cyan-500/30">
                {entry.content}
              </pre>
            </div>
          ))
        )}
        <div ref={historyEndRef} />
      </div>
      
      {/* Input Area */}
      <div className="p-4 border-t border-cyan-500/20 bg-gray-900/70">
        <div className="flex gap-2 relative">
          <div className="absolute left-3 top-1/2 -translate-y-1/2 text-cyan-400">
            <Zap className="w-4 h-4" />
          </div>
          <input
            type="text"
            value={input}
            onChange={e => setInput(e.target.value)}
            onKeyPress={e => e.key === 'Enter' && executeCommand()}
            placeholder="Enter neuro-symbolic command..."
            disabled={loading}
            className="flex-1 bg-gray-950/50 border border-cyan-500/30 rounded pl-10 pr-4 py-2 text-green-400 placeholder-gray-600 focus:outline-none focus:border-cyan-400 focus:shadow-[0_0_10px_theme('colors.cyan.500')] transition-all"
          />
          <button
            onClick={executeCommand}
            disabled={loading || !input.trim()}
            className="px-4 py-2 bg-gradient-to-r from-cyan-600 to-blue-600 hover:from-cyan-500 hover:to-blue-500 disabled:from-gray-700 disabled:to-gray-600 rounded flex items-center gap-2 transition-all duration-200 group"
          >
            <Send size={16} className="group-hover:translate-x-0.5 transition-transform" />
            <span className="hidden sm:inline">{loading ? 'Processing' : 'Send'}</span>
          </button>
        </div>
      </div>
    </div>
  );
};
