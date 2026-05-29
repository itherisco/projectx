import React, { useState, useEffect } from 'react';
import { CommandTerminal } from './components/CommandTerminal';
import { TelemetryHub } from './components/TelemetryHub';
import { GuardInterceptModal, useIntercept } from './components/GuardInterceptModal';
import { Shield, Zap, Activity, X } from 'lucide-react';
import type { InterceptNotification } from './types';

function App() {
  const [intercept, setIntercept] = useState<InterceptNotification | null>(null);
  const [matrixChars, setMatrixChars] = useState<string[]>([]);

  // Matrix rain effect
  useEffect(() => {
    const chars = 'ITERISABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    const interval = setInterval(() => {
      setMatrixChars(prev => {
        const newRow = chars[Math.floor(Math.random() * chars.length)];
        const updated = [...prev, newRow].slice(-50);
        return updated;
      });
    }, 300);
    return () => clearInterval(interval);
  }, []);

  const handleDecision = async (action_id: string, approve: boolean, lep_granted: boolean) => {
    await fetch('/api/action/respond', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        action_id,
        approve,
        lep_token: lep_granted ? 'granted' : null,
      }),
    });
  };

  useIntercept((data) => {
    setIntercept(data);
  });

  return (
    <div className="flex h-screen bg-gray-950 text-white gradient-bg relative overflow-hidden">
      {/* Matrix rain background */}
      <div className="fixed inset-0 pointer-events-none opacity-5 z-0">
        {matrixChars.map((char, i) => (
          <span
            key={i}
            className="matrix-char"
            style={{
              left: `${(i % 20) * 5}%`,
              animationDelay: `${Math.random() * 5}s`,
            }}
          >
            {char}
          </span>
        ))}
      </div>

      {/* Scanline overlay */}
      <div className="scanline pointer-events-none"></div>

      {/* Header with animated logo */}
      <header className="absolute top-0 left-0 right-0 z-20 flex items-center justify-between p-4 border-b border-cyan-500/30 bg-gray-950/80 backdrop-blur-sm">
        <div className="flex items-center gap-3">
          <Shield className="text-cyan-400 w-8 h-8" />
          <h1 className="text-2xl font-bold glitch-text" data-text="ITHERIS">
            ITHERIS
          </h1>
        </div>
        
        <div className="flex items-center gap-4">
          <div className="flex items-center gap-2 text-green-400">
            <Activity className="w-4 h-4 animate-pulse" />
            <span className="text-xs uppercase tracking-wider">System Online</span>
          </div>
          <div className="h-6 w-px bg-gray-700"></div>
          <Zap className="text-yellow-400 w-5 h-5" />
        </div>
      </header>

      {/* Main layout with header offset */}
      <div className="flex flex-1 pt-16">
        {/* Left Panel - Command Terminal */}
        <div className="flex-1 border-r border-cyan-500/20 glass-panel">
          <CommandTerminal />
        </div>

        {/* Right Panel - Telemetry Hub */}
        <div className="w-96 glass-panel">
          <TelemetryHub />
        </div>
      </div>

      {/* Guard Intercept Modal */}
      <GuardInterceptModal
        intercept={intercept}
        onClose={() => setIntercept(null)}
        onDecision={handleDecision}
      />
    </div>
  );
}

export default App;
