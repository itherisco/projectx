import React, { useState, useEffect } from 'react';
import { Activity, Cpu, MemoryStick, AlertCircle, Brain, Gauge, Shield } from 'lucide-react';

interface TelemetryData {
  phi: number;
  mcai: number;
  gws: number;
  wmc: number;
  bci: number;
  tcs: number;
  trust_level: string;
  cycle_count: number;
  alert_level: string;
  cpu_usage?: number;
  memory_usage?: number;
}

export const TelemetryHub: React.FC = () => {
  const [telemetry, setTelemetry] = useState<TelemetryData>({
    phi: 0.75,
    mcai: 0.82,
    gws: 0.68,
    wmc: 0.91,
    bci: 0.55,
    tcs: 0.73,
    trust_level: 'TRUST_ELEVATED',
    cycle_count: 1247,
    alert_level: 'normal',
    cpu_usage: 15,
    memory_usage: 52,
  });

  useEffect(() => {
    // WebSocket for real-time telemetry
    const ws = new WebSocket('ws://localhost:8000/ws/telemetry');
    
    ws.onmessage = (event) => {
      const data = JSON.parse(event.data);
      setTelemetry(prev => ({ ...prev, ...data }));
    };

    return () => ws.close();
  }, []);

  const MetricBar = ({ label, value, color }: { label: string; value: number; color: string }) => {
    const percentage = Math.min(100, Math.max(0, value * 100));
    const barColor = percentage > 70 ? color.replace('500', '400') : 
                     percentage > 40 ? color.replace('500', '500') : 
                     color.replace('500', '600');
    
    return (
      <div className="space-y-2">
        <div className="flex justify-between items-center text-xs">
          <span className="text-gray-400 uppercase tracking-wider">{label}</span>
          <span className={`${color} font-mono font-bold`}>{percentage.toFixed(1)}%</span>
        </div>
        <div className="relative h-2 bg-gray-800 rounded-full overflow-hidden neon-border">
          <div 
            className={`h-full rounded-full transition-all duration-700 ${barColor} shadow-[0_0_8px_currentColor]`}
            style={{ width: `${percentage}%` }}
          />
          <div className="absolute inset-0 bg-gradient-to-r from-transparent via-white/10 to-transparent opacity-0 group-hover:opacity-100 transition-opacity" />
        </div>
      </div>
    );
  };

  const ResourceCard = ({ icon: Icon, label, value, color }: { 
    icon: React.ElementType; 
    label: string; 
    value: string; 
    color: string;
  }) => (
    <div className="bg-gradient-to-br from-gray-900 to-gray-950 rounded-lg p-3 border border-gray-800 hover:border-cyan-500/30 transition-all duration-300">
      <div className="flex items-center gap-2 mb-2">
        <Icon size={16} className={color} />
        <span className="text-xs text-gray-500 uppercase">{label}</span>
      </div>
      <div className={`text-2xl font-bold font-mono ${color}`}>{value}</div>
    </div>
  );

  const getAlertColor = () => {
    switch (telemetry.alert_level) {
      case 'critical': return 'text-red-500';
      case 'warning': return 'text-yellow-500';
      default: return 'text-green-500';
    }
  };

  const getTrustColor = () => {
    switch (telemetry.trust_level) {
      case 'TRUST_FULL': return 'text-green-400';
      case 'TRUST_ELEVATED': return 'text-cyan-400';
      case 'TRUST_LIMITED': return 'text-yellow-400';
      case 'TRUST_MINIMAL': return 'text-orange-400';
      case 'TRUST_BLOCKED': return 'text-red-400';
      default: return 'text-gray-400';
    }
  };

  return (
    <div className="flex flex-col h-full bg-gray-900/50 text-gray-200 p-4">
      {/* Telemetry Header */}
      <div className="flex items-center justify-between mb-6">
        <div className="flex items-center gap-2">
          <Brain className="text-cyan-400" />
          <h2 className="font-bold text-cyan-400">CONSCIOUSNESS METRICS</h2>
        </div>
        <div className={`flex items-center gap-1 ${getAlertColor()}`}>
          <AlertCircle size={16} className="animate-pulse" />
          <span className="uppercase text-xs font-mono">{telemetry.alert_level}</span>
        </div>
      </div>

      {/* System Resources */}
      <div className="grid grid-cols-2 gap-3 mb-6">
        <ResourceCard 
          icon={Cpu} 
          label="CPU" 
          value={`${telemetry.cpu_usage || 0}%`} 
          color="text-blue-400" 
        />
        <ResourceCard 
          icon={MemoryStick} 
          label="Memory" 
          value={`${telemetry.memory_usage || 0}%`} 
          color="text-purple-400" 
        />
      </div>

      {/* Consciousness Metrics */}
      <div className="space-y-4 mb-6">
        <MetricBar label="Φ Integrated Info" value={telemetry.phi} color="text-cyan-400" />
        <MetricBar label="MCAI Cognitive Align" value={telemetry.mcai} color="text-blue-400" />
        <MetricBar label="GWS World Model" value={telemetry.gws} color="text-indigo-400" />
        <MetricBar label="WMC Working Memory" value={telemetry.wmc} color="text-violet-400" />
        <MetricBar label="BCI Behavioral Index" value={telemetry.bci} color="text-fuchsia-400" />
        <MetricBar label="TCS Trust Score" value={telemetry.tcs} color="text-pink-400" />
      </div>

      {/* Status Footer */}
      <div className="mt-auto pt-4 border-t border-cyan-500/20">
        <div className="flex items-center justify-between mb-3">
          <div className="flex items-center gap-2">
            <Shield className="w-4 h-4 text-cyan-400" />
            <span className="text-xs text-gray-500">Kernel Status</span>
          </div>
          <span className={`text-xs font-mono ${getTrustColor()}`}>
            {telemetry.trust_level.replace('_', ' ')}
          </span>
        </div>
        
        <div className="flex justify-between text-xs text-gray-500 font-mono">
          <span>Cycle: {telemetry.cycle_count.toLocaleString()}</span>
          <span>v1.9.0-neuro</span>
        </div>
      </div>
    </div>
  );
};
