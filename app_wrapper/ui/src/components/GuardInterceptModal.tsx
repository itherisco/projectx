import React, { useState } from 'react';
import { AlertTriangle, X, Shield, Zap, Lock } from 'lucide-react';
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
      case 'critical': return 'text-red-500 bg-red-500/10 border-red-500/30';
      case 'high': return 'text-orange-500 bg-orange-500/10 border-orange-500/30';
      case 'medium': return 'text-yellow-500 bg-yellow-500/10 border-yellow-500/30';
      default: return 'text-cyan-500 bg-cyan-500/10 border-cyan-500/30';
    }
  };

  const getRiskIconColor = () => {
    switch (intercept.risk_level.toLowerCase()) {
      case 'critical': return 'text-red-500';
      case 'high': return 'text-orange-500';
      case 'medium': return 'text-yellow-500';
      default: return 'text-cyan-500';
    }
  };

  return createPortal(
    <div className="fixed inset-0 bg-black/80 backdrop-blur-sm flex items-center justify-center z-50 p-4">
      <div className="bg-gradient-to-br from-gray-900 to-gray-950 border border-gray-700 rounded-xl w-full max-w-md shadow-2xl shadow-cyan-500/20 transform transition-all">
        {/* Modal Header */}
        <div className="flex items-center justify-between p-4 border-b border-gray-800 bg-gray-900/50">
          <div className="flex items-center gap-3">
            <AlertTriangle className={`w-6 h-6 ${getRiskIconColor()} animate-pulse`} />
            <div>
              <h3 className="font-bold text-red-400 uppercase tracking-wider">KERNEL INTERCEPT</h3>
              <p className="text-xs text-gray-500">Action requires approval</p>
            </div>
          </div>
          <button 
            onClick={onClose} 
            className="text-gray-400 hover:text-white transition-colors"
          >
            <X size={20} />
          </button>
        </div>

        {/* Modal Content */}
        <div className="p-5 space-y-4">
          <div className="space-y-3">
            <div>
              <span className="text-gray-500 text-xs uppercase tracking-wider">Action Type</span>
              <p className="font-mono text-cyan-400 font-bold mt-1">{intercept.action_type}</p>
            </div>
            
            <div>
              <span className="text-gray-500 text-xs uppercase tracking-wider">Target</span>
              <p className="font-mono text-sm break-all mt-1 text-gray-300">{intercept.target}</p>
            </div>

            <div>
              <span className="text-gray-500 text-xs uppercase tracking-wider">Risk Level</span>
              <p className={`inline-block font-bold px-2 py-1 rounded mt-1 text-xs uppercase ${getRiskColor()}`}>
                {intercept.risk_level}
              </p>
            </div>

            {intercept.lep_required && (
              <div className="border-t border-gray-800 pt-4 mt-4">
                <label className="flex items-start gap-3 cursor-pointer p-3 bg-gray-900/50 rounded border border-gray-800 hover:border-cyan-500/30 transition-all">
                  <input
                    type="checkbox"
                    checked={lepGranted}
                    onChange={e => setLepGranted(e.target.checked)}
                    className="w-4 h-4 mt-0.5 accent-cyan-500"
                  />
                  <div>
                    <span className="text-sm font-medium flex items-center gap-2">
                      <Lock className="w-4 h-4" />
                      Grant LEP Token
                    </span>
                    <span className="text-xs text-gray-500 block mt-1">
                      Bypass future approvals for this action type
                    </span>
                  </div>
                </label>
              </div>
            )}
          </div>
        </div>

        {/* Action Buttons */}
        <div className="flex gap-3 p-4 border-t border-gray-800 bg-gray-900/50">
          <button
            onClick={() => handleDecision(false)}
            className="flex-1 px-4 py-3 bg-gradient-to-r from-red-600/20 to-red-500/20 hover:from-red-600/30 hover:to-red-500/30 border border-red-500/30 rounded-lg text-red-400 font-bold uppercase tracking-wider transition-all duration-200 hover:shadow-[0_0_10px_theme('colors.red.500')]"
          >
            DENY
          </button>
          <button
            onClick={() => handleDecision(true)}
            className="flex-1 px-4 py-3 bg-gradient-to-r from-green-600/20 to-green-500/20 hover:from-green-600/30 hover:to-green-500/30 border border-green-500/30 rounded-lg text-green-400 font-bold uppercase tracking-wider transition-all duration-200 hover:shadow-[0_0_10px_theme('colors.green.500')]"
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
  const [ws, setWs] = useState<WebSocket | null>(null);

  useEffect(() => {
    const socket = new WebSocket('ws://localhost:8000/ws/intercept');
    
    socket.onmessage = (event) => {
      const data = JSON.parse(event.data);
      onIntercept(data);
    };

    setWs(socket);

    return () => socket.close();
  }, [onIntercept]);

  return ws;
};
