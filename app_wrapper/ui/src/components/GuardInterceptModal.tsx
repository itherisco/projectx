import React, { useState, useEffect } from 'react';
import { AlertTriangle, X } from 'lucide-react';
import { createPortal } from 'react-dom';
import type { InterceptNotification } from '../types';

interface GuardInterceptModalProps {
  intercept: InterceptNotification | null;
  onClose: () => void;
  onDecision: (action_id: string, approve: boolean, lep_granted: boolean) => void;
}

export const GuardInterceptModal: React.FC<GuardInterceptModalProps> = ({
  intercept,
  onClose,
  onDecision,
}) => {
  const [lepGranted, setLepGranted] = useState(false);

  if (!intercept) return null;

  const handleDecision = (approve: boolean) => {
    onDecision(intercept.action_id, approve, lepGranted);
    onClose();
  };

  const getRiskColor = () => {
    switch (intercept.risk_level.toLowerCase()) {
      case 'critical': return 'text-red-500';
      case 'high': return 'text-orange-500';
      case 'medium': return 'text-yellow-500';
      default: return 'text-blue-500';
    }
  };

  return createPortal(
    <div className="fixed inset-0 bg-black/70 flex items-center justify-center z-50">
      <div className="bg-gray-900 border border-gray-700 rounded-lg w-full max-w-md mx-4">
        <div className="flex items-center justify-between p-4 border-b border-gray-800">
          <div className="flex items-center gap-2">
            <AlertTriangle className={getRiskColor()} />
            <h3 className="font-semibold">KERNEL INTERCEPT</h3>
          </div>
          <button onClick={onClose} className="text-gray-400 hover:text-white">
            <X size={20} />
          </button>
        </div>

        <div className="p-4 space-y-3">
          <div>
            <span className="text-gray-500 text-xs">Action Type</span>
            <p className="font-mono">{intercept.action_type}</p>
          </div>
          
          <div>
            <span className="text-gray-500 text-xs">Target</span>
            <p className="font-mono text-sm break-all">{intercept.target}</p>
          </div>

          <div>
            <span className="text-gray-500 text-xs">Risk Level</span>
            <p className={`font-bold ${getRiskColor()}`}>{intercept.risk_level}</p>
          </div>

          {intercept.lep_required && (
            <div className="border-t border-gray-800 pt-3">
              <label className="flex items-center gap-2 cursor-pointer">
                <input
                  type="checkbox"
                  checked={lepGranted}
                  onChange={e => setLepGranted(e.target.checked)}
                  className="w-4 h-4"
                />
                <span className="text-sm">Grant LEP Token (bypass future approvals)</span>
              </label>
            </div>
          )}
        </div>

        <div className="flex gap-2 p-4 border-t border-gray-800">
          <button
            onClick={() => handleDecision(false)}
            className="flex-1 px-4 py-2 bg-red-600 hover:bg-red-700 rounded"
          >
            DENY
          </button>
          <button
            onClick={() => handleDecision(true)}
            className="flex-1 px-4 py-2 bg-green-600 hover:bg-green-700 rounded"
          >
            APPROVE
          </button>
        </div>
      </div>
    </div>,
    document.body
  );
};

// Hook for WebSocket intercept connection
export const useIntercept = (onIntercept: (data: InterceptNotification) => void) => {
  useEffect(() => {
    const ws = new WebSocket('ws://localhost:8000/ws/intercept');
    
    ws.onmessage = (event) => {
      const data = JSON.parse(event.data);
      onIntercept(data);
    };

    return () => ws.close();
  }, [onIntercept]);
};
