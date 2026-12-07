export interface Disk {
  name: string;
  path: string;
  model: string;
  vendor: string;
  serial: string;
  size: number;
  kind: "hdd" | "ssd" | "nvme" | "usb" | "sd" | "virtual";
  transport: string | null;
  rotational: boolean;
  removable: boolean;
  partitions: { name: string; size: number; fstype: string | null; label: string | null; mountpoints: string[] }[];
  mounts: string[];
  status: "available" | "has_data" | "volume" | "raid" | "raid_member" | "system" | "mounted";
  status_detail: string;
  md?: string[];
  volume: string | null;
  array: string | null;
  selectable: boolean;
  health: "good" | "warning" | "failing" | "unknown";
  temperature: number | null;
  power_on_hours: number | null;
}

export interface Member {
  part: string;
  disk: string;
  state: "active" | "spare" | "faulty" | "rebuilding" | "syncing";
  /** may be taken out of the array now (a spare, a failed disk, an extra mirror, a failing disk) */
  removable?: boolean;
  remove_reason?: string | null;
  slot?: string;
  model: string;
  size: number;
  kind: string;
}

export type StorageStatus =
  | "healthy"
  | "degraded"
  | "rebuilding"
  | "building"
  | "reshaping"
  | "syncing"
  | "checking"
  | "failed"
  | "missing"
  | "unmounted";

export interface SyncInfo {
  sync_action: string;
  sync_progress: number | null;
  sync_speed_kbs: number;
  /** seconds left at the current speed */
  sync_eta?: number | null;
  label?: string;
}

export interface RaidArray {
  name: string;
  level: string;
  created: number | null;
  /** volumes on this array; several share it through LVM */
  volumes: string[];
  size: number;
  /** space for more volumes */
  free: number;
  lvm: boolean;
  members: Member[];
  sync: SyncInfo | null;
  raid_disks?: number;
  degraded?: number;
  status: StorageStatus;
  status_detail: string;
  fault_tolerance: number;
}

export interface Volume {
  name: string;
  level: string;
  fs: string;
  mountpoint: string;
  created: number | null;
  mounted: boolean;
  size: number;
  used: number;
  free: number;
  array: string | null;
  disk: string | null;
  members: Member[];
  sync: SyncInfo | null;
  shares: string[];
  can_expand_fs: boolean;
  status: StorageStatus;
  status_detail: string;
  fault_tolerance: number;
  /** on a RAID's LVM pool: its size can change between min_size and max_size */
  resizable: boolean;
  lv_size: number;
  min_size: number;
  max_size: number;
}

export interface VolumeSources {
  arrays: { name: string; level: string; size: number; free: number; volumes: string[]; status: StorageStatus }[];
  disks: { name: string; model: string; size: number; kind: string; status: string }[];
}

export interface RaidOption {
  id: string;
  label: string;
  min_disks: number;
  supports_spares: boolean;
  description: string;
  read_perf: number;
  write_perf: number;
  available: boolean;
  reason: string | null;
  usable_bytes: number;
  raw_bytes: number;
  fault_tolerance: number;
  recommended: boolean;
  warnings: string[];
}

export type Access = "ro" | "rw";

export interface Share {
  name: string;
  volume: string;
  folder: string;
  description: string;
  guest: "none" | "ro";
  users: Record<string, Access>;
  groups: Record<string, Access>;
  smb: { enabled: boolean; browseable: boolean; recycle_bin: boolean; time_machine: boolean };
  nfs: { enabled: boolean; clients: { host: string; access: Access }[]; squash: "all" | "root" | "none"; insecure: boolean };
  path: string | null;
  created?: number;
}

export interface User {
  name: string;
  uid: number;
  full_name: string;
  admin: boolean;
  disabled: boolean;
  smb: boolean;
  groups: string[];
}

export interface Group {
  name: string;
  members: string[];
  description: string;
}

export interface Job {
  id: string;
  title: string;
  user: string;
  status: "queued" | "running" | "success" | "error";
  error: string | null;
  started: number;
  finished: number | null;
  log?: string[];
}

export interface Service {
  id: string;
  unit: string | null;
  installed: boolean;
  active: boolean;
  enabled: boolean;
  label: string;
  description: string;
  app?: boolean;
  // SD-card protection: what is written to the system disk now, or what it saved
  writes?: {
    disk: string;
    measured: { hours: number; disk_bytes?: number; disk_ops?: number; log_bytes?: number; log_ops?: number } | null;
    saved: { days: number; bytes: number; ops: number; per_day_bytes: number } | null;
    used_mb: number | null;
    size_mb: number;
    synced_at: number | null;
    restart_needed: boolean;
    recommended: string | null;
    active_since: number | null;
  };
}

export interface SysInfo {
  hostname: string;
  os: string;
  kernel: string;
  arch: string;
  model: string;
  cpu: string;
  cores: number;
  memory: number;
  boot_time: number;
  addresses: { iface: string; address: string; family: number; up: boolean; speed: number }[];
  version?: string;
}

export interface Point {
  ts: number;
  cpu: number;
  mem_used: number;
  mem_total: number;
  temp: number | null;
  load: number[];
  rx: number;
  tx: number;
  read: number;
  write: number;
}

export interface Alert {
  level: "critical" | "warning";
  title: string;
  detail: string;
  link: string;
  action: string;
  since: number;
}

export interface Dashboard {
  info: SysInfo;
  /** the cards' charts: the last 30 minutes in 20-second steps */
  history: Point[];
  /** the latest 2-second sample */
  now?: Point | null;
  volumes: Volume[];
  disks: Pick<Disk, "name" | "model" | "size" | "kind" | "status" | "health" | "temperature" | "volume" | "array">[];
  services: Service[];
  alerts: Alert[];
  shares: number;
  share_list: { name: string; volume: string; smb: boolean; nfs: boolean; time_machine: boolean }[];
  arrays: RaidArray[];
  onedrive: {
    connected: boolean;
    email: string | null;
    used: number | null;
    total: number | null;
    tasks: number;
    running: number;
    errors: number;
  } | null;
  backups: { name: string; tasks: number; connected: boolean; running: boolean; failed: number; last: number | null; used: number | null; total: number | null }[];
  users: number;
  jobs: Job[];
}

export interface Settings {
  workgroup: string;
  server_string: string;
  smb_min_protocol: string;
  smb_macos_compat: boolean;
  hostname: string;
  timezone: string;
  smb_protocols: string[];
  date_format: string;
  time_format: string;
}

export interface Activity {
  ts: number;
  user: string;
  message: string;
  level: "info" | "warning" | "error";
  category: string;
  /** a background task: its step-by-step details are at /api/jobs/<job> */
  job?: string;
}

export interface UpdateStatus {
  state: "idle" | "running" | "success" | "failed";
  step?: "starting" | "download" | "backup" | "install" | "restart" | "rollback" | "done";
  from?: string;
  target?: string;
  user?: string;
  started?: number;
  finished?: number;
  error?: string;
  log?: string[];
  /** when each step began (server clock) */
  times?: Partial<Record<string, number>>;
  /** seconds each step usually takes on this NAS (from the last updates); null the first time */
  expect?: Record<"download" | "backup" | "install" | "restart", number> | null;
}

export interface UpdateInfo {
  current: string;
  interval_hours: number;
  auto_install: boolean;
  /** when a new version installs by itself (hh:mm) */
  auto_time: string;
  latest: string | null;
  available: boolean;
  name: string | null;
  notes: string | null;
  url: string | null;
  published_at: string | null;
  checked_at: number | null;
  error: string | null;
  repo: string;
  status: UpdateStatus;
}

export interface EntraConfig {
  tenant: string;
  client_id: string;
  secret_set: boolean;
  domain: string;
  configured: boolean;
  secret_expires: string;
  remind_days: number;
  remind_to: string[];
  expiry: { date: string; days: number; remind: boolean } | null;
}

export interface EntraCheck {
  name: string;
  ok: boolean;
  detail: string;
}

export interface SmtpConfig {
  host: string;
  port: number;
  security: "starttls" | "ssl" | "none";
  username: string;
  sender: string;
  password_set: boolean;
  configured: boolean;
}

export interface NotificationSettings {
  recipients: string[];
  events: Record<string, boolean>;
  labels: Record<string, string>;
  smtp: boolean;
  /** where the buttons in emails lead: the addresses Talon was opened with */
  links?: { label: string; url: string }[];
}

export type Schedule = { kind: "manual" } | { kind: "interval"; minutes: number } | { kind: "daily"; time: string };

export interface CloudTask {
  id: string;
  name: string;
  direction: "pull" | "push" | "bisync";
  remote: string;
  volume: string;
  folder: string;
  schedule: Schedule;
  bwlimit: string;
  delete: boolean;
  versions: boolean;
  max_delete: number;
  retries?: number;
  source_file?: boolean;
  verify?: "off" | "quick" | "full";
  full_check?: FullCheck;
  next_full_check?: number | null;
  last_verify?: VerifyResult | null;
  estimate?: VerifyEstimate | null;
  created: number;
  next_run: number | null;
  last: { started: number; finished: number; status: "success" | "error" | "cancelled"; files: number; bytes: number; error: string | null } | null;
  running: { started: number; files: number; total_files: number; bytes: number; total_bytes: number; speed: number; percent: number | null; comparing: boolean; checks: number; total_checks: number; listed: number; idle: number; throttled: number | null;
    phase: "comparing" | "copying" | "verifying" | "fixing"; mode: "run" | "quick" | "full"; eta: number | null; read_speed: number | null } | null;
}

export type FullCheck =
  | { kind: "never" }
  | { kind: "weekly"; weekday: number; time: string }
  | { kind: "monthly"; day: number; time: string };

export interface VerifyResult {
  mode: "quick" | "full";
  started: number;
  finished: number;
  status: "ok" | "fixed" | "failed" | "error";
  checked: number;
  missing: number;
  different: number;
  errors: number;
  fixed: number;
  unresolved: { kind: "missing" | "different" | "error"; path: string }[];
  unresolved_count: number;
  error: string | null;
}

export interface VerifyEstimate {
  files: number | null;
  bytes: number | null;
  quick_secs: number | null;
  full_secs: number | null;
  speed: number | null;
  speed_source?: "test" | "check" | null;
  measuring: boolean;
}

export interface OneDriveStatus {
  enabled: boolean;
  entra: EntraConfig;
  connected: boolean;
  account: { name: string; email: string; drive_type: string; used: number; total: number; connected_at: number } | null;
  rclone: { installed: boolean; installing: boolean };
  tasks: CloudTask[];
}

export type TaskSchedule =
  | { kind: "manual" }
  | { kind: "startup" }
  | { kind: "interval"; minutes: number }
  | { kind: "daily"; time: string }
  | { kind: "weekly"; weekday: number; time: string }
  | { kind: "monthly"; day: number; time: string }
  | { kind: "cron"; cron: string };

export interface ScheduledTask {
  id: string;
  name: string;
  script: string;
  run_as: string;
  timeout: number;
  schedule: TaskSchedule;
  schedule_label: string;
  notify: boolean;
  skip_if_running: boolean;
  enabled: boolean;
  created: number;
  next_run: number | null;
  last: { started: number; finished: number; status: "success" | "error" | "cancelled"; exit_code: number } | null;
  running: { started: number; percent: number | null } | null;
}

export interface TaskRun {
  id: string;
  started: number;
  finished: number | null;
  status: "running" | "success" | "error" | "cancelled";
  exit_code: number | null;
  trigger: string;
  output: string;
  /** running: seconds since the script last printed something */
  idle?: number;
  /** running: progress the script reports (rsync --info=progress2, or "PROGRESS 45") */
  progress?: { percent: number; source: "rsync" | "script"; bytes?: number; speed?: number; eta?: number | null } | null;
  /** running: how long the last successful run took, in seconds */
  last_took?: number | null;
}
