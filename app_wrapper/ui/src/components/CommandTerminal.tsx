import React, { useState, useRef, useEffect } from 'react';
import { Send, Terminal } from 'lucide-react';

interface CommandEntry {
  id: string;
  role: 'user' | 'itheris' | 'system';
  content: string;
  timestamp: string;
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
      };
      setHistory(prev => [...prev, itherisEntry]);
    } catch (error) {
      const errorEntry: CommandEntry = {
        id: crypto.randomUUID(),
        role: 'system',
        content: `Error: ${error.message}`,
        timestamp: new Date().toLocaleTimeString(),
      };
      setHistory(prev => [...prev, errorEntry]);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="flex flex-col h-full bg-gray-950 text-green-400 font-mono">
      <div className="flex items-center gap-2 p-3 border-b border-gray-800">
        <Terminal size={18} />
        <h2 className="font-semibold">Command Terminal</h2>
      </div>
      
      <div className="flex-1 overflow-y-auto p-3 space-y-2">
        {history.map(entry => (
          <div key={entry.id} className="space-y-1">
            <div className="flex items-baseline gap-2">
              <span className={
                entry.role === 'user' ? 'text-blue-400' :
                entry.role === 'itheris' ? 'text-green-400' :
                'text-yellow-400'
              }>
                {entry.role === 'user' ? '>' : entry.role === 'itheris' ? '🤖' : '⚠'} 
              </span>
              <span className="text-gray-500 text-xs">[{entry.timestamp}]</span>
            </div>
            <pre className="whitespace-pre-wrap text-sm pl-4">{entry.content}</pre>
          </div>
        ))}
        <div ref={historyEndRef} />
      </div>
      
      <div className="p-3 border-t border-gray-800">
        <div className="flex gap-2">
          <input
            type="text"
            value={input}
            onChange={e => setInput(e.target.value)}
            onKeyPress={e => e.key === 'Enter' && executeCommand()}
            placeholder="Enter command..."
            disabled={loading}
            className="flex-1 bg-gray-900 border border-gray-700 rounded px-3 py-2 text-green-400 placeholder-gray-600 focus:outline-none focus:border-green-500"
          />
          <button
            onClick={executeCommand}
            disabled={loading || !input.trim()}
            className="px-4 py-2 bg-green-600 hover:bg-green-700 disabled:bg-gray-700 rounded flex items-center gap-2"
          >
            <Send size={16} />
            {loading ? '...' : 'Send'}
          </button>
        </div>
      </div>
    </div>
  );
};
