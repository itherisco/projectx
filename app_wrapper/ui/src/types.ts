export interface CommandEntry {
  id: string;
  role: 'user' | 'itheris' | 'system';
  content: string;
  timestamp: string;
}

export interface InterceptNotification {
  action_id: string;
  action_type: string;
  target: string;
  risk_level: string;
  requested_by: string;
  timestamp: string;
  lep_required?: boolean;
}

export interface TelemetryData {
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
