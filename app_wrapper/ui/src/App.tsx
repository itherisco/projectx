import React, { useState } from 'react';
import { CommandTerminal } from './components/CommandTerminal';
import { TelemetryHub } from './components/TelemetryHub';
import { GuardInterceptModal, useIntercept } from './components/GuardInterceptModal';

function App() {
  const [intercept, setIntercept] = useState<InterceptNotification | null>(null);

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
    <div className="flex h-screen bg-gray-950 text-white">
      {/* Left Panel - Command Terminal */}
      <div className="flex-1 border-r border-gray-800">
        <CommandTerminal />
      </div>

      {/* Right Panel - Telemetry Hub */}
      <div className="w-96">
        <TelemetryHub />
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
