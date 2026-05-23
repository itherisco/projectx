import React, { useState, useEffect } from 'react';
import { Activity, Cpu, MemoryStick, AlertCircle } from 'lucide-react';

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
  });

  useEffect(() => {
    // WebSocket for real-time telemetry
    const ws = new WebSocket('ws://localhost:8000/ws/telemetry');
    
    ws.onmessage = (event) => {
      const data = JSON.parse(event.data);
      setTelemetry(data);
    };

    return () => ws.close();
  }, []);

  const MetricBar = ({ label, value, color }: { label: string; value: number; color: string }) => (
    <div className="space-y-1">
      <div className="flex justify-between text-xs">
        <span>{label}</span>
        <span>{(value * 100).toFixed(0)}%</span>
      </div>
      <div className="h-2 bg-gray-800 rounded-full overflow-hidden">
        <div 
          className={`h-full rounded-full transition-all duration-500 ${color}`}
          style={{ width: `${value * 100}%` }}
        />
      </div>
    </div>
  );

  const getAlertColor = () => {
    switch (telemetry.alert_level) {
      case 'critical': return 'text-red-500';
      case 'warning': return 'text-yellow-500';
      default: return 'text-green-500';
    }
  };

  return (
    <div className="flex flex-col h-full bg-gray-950 text-gray-200 p-4">
      <div className="flex items-center justify-between mb-4">
        <div className="flex items-center gap-2">
          <Activity className="text-green-400" />
          <h2 className="font-semibold">Telemetry Hub</h2>
        </div>
        <div className={`flex items-center gap-1 ${getAlertColor()}`}>
          <AlertCircle size={16} />
          <span className="uppercase text-xs">{telemetry.alert_level}</span>
        </div>
      </div>

      <div className="grid grid-cols-2 gap-4 mb-4">
        <div className="bg-gray-900 rounded p-3">
          <div className="flex items-center gap-2 mb-2">
            <Cpu size={16} className="text-blue-400" />
            <span className="text-xs text-gray-400">CPU</span>
          </div>
          <span className="text-2xl font-bold">15%</span>
        </div>
        <div className="bg-gray-900 rounded p-3">
          <div className="flex items-center gap-2 mb-2">
            <MemoryStick size={16} className="text-purple-400" />
            <span className="text-xs text-gray-400">Memory</span>
          </div>
          <span className="text-2xl font-bold">4.2/8GB</span>
        </div>
      </div>

      <div className="space-y-3">
        <MetricBar label="Φ (Integrated Information)" value={telemetry.phi} color="bg-cyan-500" />
        <MetricBar label="MCAI (Model Confidence)" value={telemetry.mcai} color="bg-blue-500" />
        <MetricBar label="GWS (Goal Alignment)" value={telemetry.gws} color="bg-indigo-500" />
        <MetricBar label="WMC (Working Memory)" value={telemetry.wmc} color="bg-violet-500" />
        <MetricBar label="BCI (Behavioral Coherence)" value={telemetry.bci} color="bg-fuchsia-500" />
        <MetricBar label="TCS (Trust Confidence)" value={telemetry.tcs} color="bg-pink-500" />
      </div>

      <div className="mt-auto pt-4 border-t border-gray-800">
        <div className="flex justify-between text-xs text-gray-500">
          <span>Cycle: {telemetry.cycle_count}</span>
          <span>{telemetry.trust_level.replace('_', ' ')}</span>
        </div>
      </div>
    </div>
  );
};
