using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

namespace NetMonitor
{
    // ── 송수신 그래프 ───────────────────────────────────────────
    public class GraphPanel : Panel
    {
        readonly ThroughputMonitor mon;
        public readonly HashSet<string> Hidden = new HashSet<string>();   // 그래프에서 숨길 어댑터 이름 (기본: 전부 표시)

        public GraphPanel(ThroughputMonitor monitor)
        {
            mon = monitor;
            DoubleBuffered = true;
            BackColor = Color.White;
            ResizeRedraw = true;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            Graphics g = e.Graphics;
            g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            int padL = 80, padR = 12, padT = 10, padB = 12;
            int w = ClientSize.Width - padL - padR, h = ClientSize.Height - padT - padB;
            if (w < 20 || h < 20) return;

            double max = 10 * 1024;
            foreach (KeyValuePair<string, Series> kv in mon.Items)
            {
                if (Hidden.Contains(kv.Key)) continue;   // 숨긴 어댑터는 세로 눈금 계산에서도 제외
                Series s = kv.Value;
                foreach (double v in s.Rx) if (v > max) max = v;
                foreach (double v in s.Tx) if (v > max) max = v;
            }
            max *= 1.1;

            using (Pen grid = new Pen(Color.Gainsboro))
            {
                for (int i = 0; i <= 4; i++)
                {
                    float y = padT + h * i / 4f;
                    g.DrawLine(grid, padL, y, padL + w, y);
                    g.DrawString(Store.FormatRate(max * (4 - i) / 4), Font, Brushes.DimGray, 2, y - 7);
                }
            }
            float step = w / (float)(ThroughputMonitor.MaxPoints - 1);
            foreach (KeyValuePair<string, Series> kv in mon.Items)
            {
                if (Hidden.Contains(kv.Key)) continue;
                Series s = kv.Value;
                int n = s.Rx.Count;
                if (n < 2) continue;
                for (int k = 0; k < 2; k++)
                {
                    List<double> list = k == 0 ? s.Rx : s.Tx;
                    PointF[] pts = new PointF[n];
                    for (int i = 0; i < n; i++)
                        pts[i] = new PointF(padL + (ThroughputMonitor.MaxPoints - n + i) * step,
                                            (float)(padT + h - list[i] / max * h));
                    using (Pen pen = new Pen(s.Color, 2))
                    {
                        if (k == 1) pen.DashStyle = System.Drawing.Drawing2D.DashStyle.Dash;
                        g.DrawLines(pen, pts);
                    }
                }
            }
        }
    }

    // ── 규칙 추가 / 기본 인터페이스 선택 다이얼로그 ─────────────────
    public class RuleDialog : Form
    {
        readonly TextBox tbTarget = new TextBox();
        readonly CheckedListBox clb = new CheckedListBox();
        readonly NumericUpDown num = new NumericUpDown();
        readonly bool noTargetMode;

        public string Target { get { return tbTarget.Text.Trim(); } }
        public int Metric { get { return (int)num.Value; } }
        public List<string> Interfaces = new List<string>();

        public RuleDialog(string title, bool single, bool noTarget)
        {
            noTargetMode = noTarget;
            Text = title; StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
            ShowInTaskbar = false; Font = SystemFonts.MessageBoxFont;
            int y = 12;
            if (!noTarget)
            {
                Label l = new Label { Text = "목적지 (도메인 또는 IP)", Left = 12, Top = 12, AutoSize = true };
                tbTarget.SetBounds(12, 32, 380, 24);
                Controls.Add(l); Controls.Add(tbTarget); y = 66;
            }
            Controls.Add(new Label
            {
                Text = single ? "인터페이스 선택" : "인터페이스 체크 (위쪽이 우선순위 높음, 비활성이어도 예비로 가능)",
                Left = 12, Top = y, AutoSize = true
            });
            clb.SetBounds(12, y + 22, 340, 150); clb.CheckOnClick = true;
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                clb.Items.Add(n.Name + "  [" + n.OperationalStatus + "]" + Store.NetSuffix(n));
            }
            Controls.Add(clb);
            if (single) clb.ItemCheck += OnSingleCheck;
            else
            {
                Button up = new Button { Text = "▲", Left = 358, Top = y + 22, Width = 34, Height = 28 };
                Button dn = new Button { Text = "▼", Left = 358, Top = y + 54, Width = 34, Height = 28 };
                up.Click += delegate { MoveItem(-1); }; dn.Click += delegate { MoveItem(1); };
                Controls.Add(up); Controls.Add(dn);
            }
            if (!noTarget)
            {
                Controls.Add(new Label { Text = "메트릭", Left = 12, Top = y + 185, AutoSize = true });
                num.Minimum = 1; num.Maximum = 9999; num.Value = 1; num.SetBounds(70, y + 182, 70, 24);
                Controls.Add(num);
            }
            Button ok = new Button { Text = "확인", Left = 222, Top = y + 220, DialogResult = DialogResult.OK };
            Button cancel = new Button { Text = "취소", Left = 312, Top = y + 220, DialogResult = DialogResult.Cancel };
            Controls.Add(ok); Controls.Add(cancel);
            AcceptButton = ok; CancelButton = cancel;
            ClientSize = new Size(410, y + 260);
        }

        void OnSingleCheck(object s, ItemCheckEventArgs e)
        {
            if (e.NewValue != CheckState.Checked) return;
            for (int i = 0; i < clb.Items.Count; i++) if (i != e.Index) clb.SetItemChecked(i, false);
        }

        void MoveItem(int dir)
        {
            int i = clb.SelectedIndex, j = i + dir;
            if (i < 0 || j < 0 || j >= clb.Items.Count) return;
            object ti = clb.Items[i], tj = clb.Items[j];
            bool ci = clb.GetItemChecked(i), cj = clb.GetItemChecked(j);
            clb.Items[i] = tj; clb.SetItemChecked(i, cj);
            clb.Items[j] = ti; clb.SetItemChecked(j, ci);
            clb.SelectedIndex = j;
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (DialogResult == DialogResult.OK)
            {
                Interfaces.Clear();
                foreach (int i in clb.CheckedIndices)
                {
                    string s = clb.Items[i].ToString();
                    Interfaces.Add(s.Substring(0, s.IndexOf("  [", StringComparison.Ordinal)));   // 첫 "  [" 기준: 뒤에 붙은 SSID에 "  ["가 있어도 안전
                }
                if (Interfaces.Count == 0 || (!noTargetMode && Target.Length == 0))
                {
                    MessageBox.Show(this, "목적지와 인터페이스를 입력/선택하세요.");
                    e.Cancel = true; return;
                }
            }
            base.OnFormClosing(e);
        }
    }

    // ── 규칙 추가 창: 목적지 입력 → (DNS 서버를 골라) IP 조회 → 어댑터 선택 ─────────
    public class AddRuleDialog : Form
    {
        readonly TextBox tbTarget = new TextBox();
        readonly ComboBox cmbDns = new ComboBox();
        readonly Button btnLookup = new Button();
        readonly CheckedListBox clbIps = new CheckedListBox();
        readonly Label lblLookup = new Label();
        readonly RadioButton rbDomain = new RadioButton(), rbIps = new RadioButton();
        readonly CheckedListBox clb = new CheckedListBox();
        readonly NumericUpDown num = new NumericUpDown();

        public List<string> SelectedIps = new List<string>();
        public List<string> Interfaces = new List<string>();
        public string Target { get { return NormalizeTarget(tbTarget.Text); } }

        // 한글 IME 상태에서 입력한 전각 문자(１９２．１６８．０．１)나 마침표(。), 보이지 않는 공백이 섞여도
        // IP/도메인으로 인식되도록 반각으로 바꾼다. (전각이면 IP로 인식되지 않아 도메인으로 조회하다 실패한다)
        public static string NormalizeTarget(string text)
        {
            string t = (text ?? "").Normalize(System.Text.NormalizationForm.FormKC);
            t = t.Replace('。', '.');
            foreach (char z in new char[] { '​', '‌', '‍', '﻿' }) t = t.Replace(z.ToString(), "");
            return t.Trim();
        }

        public int Metric { get { return (int)num.Value; } }
        bool IsIp { get { IPAddress a; return IPAddress.TryParse(Target, out a); } }

        // 비우면 시스템 기본 DNS. "8.8.8.8 (Google)" 같은 표시에서 주소만 꺼낸다.
        public string DnsServer
        {
            get
            {
                string t = cmbDns.Text.Trim();
                if (IsIp || t.Length == 0 || t.StartsWith("시스템")) return "";
                return t.Split(' ')[0];
            }
        }

        // true: 조회된 IP를 하나하나 고정 규칙으로 저장 / false: 도메인 규칙으로 저장(동기화 때마다 재조회)
        public bool SaveAsIps { get { return !IsIp && rbIps.Checked; } }

        public AddRuleDialog()
        {
            Text = "규칙 추가 (목적지 → 어댑터)"; StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
            ShowInTaskbar = false; Font = SystemFonts.MessageBoxFont;

            Controls.Add(new Label { Text = "목적지 (도메인 또는 IP)", Left = 12, Top = 12, AutoSize = true });
            tbTarget.SetBounds(12, 32, 300, 24);
            btnLookup.Text = "IP 조회"; btnLookup.SetBounds(320, 31, 72, 26);
            Controls.Add(tbTarget); Controls.Add(btnLookup);

            Controls.Add(new Label { Text = "조회에 쓸 DNS 서버 (직접 입력 가능)", Left = 12, Top = 66, AutoSize = true });
            cmbDns.SetBounds(12, 86, 220, 24);
            cmbDns.Items.AddRange(new object[] { "시스템 기본", "8.8.8.8 (Google)", "1.1.1.1 (Cloudflare)", "9.9.9.9 (Quad9)", "168.126.63.1 (KT)" });
            cmbDns.SelectedIndex = 0;
            Controls.Add(cmbDns);

            Controls.Add(new Label { Text = "조회된 IP (체크한 것이 대상)", Left = 12, Top = 122, AutoSize = true });
            clbIps.SetBounds(12, 142, 380, 88); clbIps.CheckOnClick = true;
            Controls.Add(clbIps);
            lblLookup.SetBounds(12, 234, 380, 34); lblLookup.ForeColor = SystemColors.GrayText;
            lblLookup.Text = "도메인을 입력하고 'IP 조회'를 누르면 이 DNS 서버가 돌려주는 IP를 전부 보여줍니다.";
            Controls.Add(lblLookup);

            Controls.Add(new Label { Text = "저장 방식", Left = 12, Top = 272, AutoSize = true });
            rbDomain.SetBounds(12, 292, 380, 40); rbDomain.Checked = true;
            rbDomain.Text = "도메인 규칙으로 저장 (권장) — 동기화할 때마다 이 DNS로 다시 조회해서 새 IP는 추가하고 사라진 IP는 제거합니다";
            rbIps.SetBounds(12, 334, 380, 40);
            rbIps.Text = "체크한 IP를 고정 규칙으로 저장 — 목록이 바뀌지 않습니다 (서비스가 IP를 바꾸면 직접 고쳐야 함)";
            Controls.Add(rbDomain); Controls.Add(rbIps);

            Controls.Add(new Label { Text = "어댑터 체크 (위쪽이 우선순위 높음, 비활성이어도 예비로 가능)", Left = 12, Top = 382, AutoSize = true });
            clb.SetBounds(12, 404, 340, 120); clb.CheckOnClick = true;
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                clb.Items.Add(n.Name + "  [" + n.OperationalStatus + "]" + Store.NetSuffix(n));
            }
            Controls.Add(clb);
            Button up = new Button { Text = "▲", Left = 358, Top = 404, Width = 34, Height = 28 };
            Button dn = new Button { Text = "▼", Left = 358, Top = 436, Width = 34, Height = 28 };
            up.Click += delegate { MoveItem(-1); }; dn.Click += delegate { MoveItem(1); };
            Controls.Add(up); Controls.Add(dn);

            Controls.Add(new Label { Text = "메트릭", Left = 12, Top = 534, AutoSize = true });
            num.Minimum = 1; num.Maximum = 9999; num.Value = 1; num.SetBounds(70, 531, 70, 24);
            Controls.Add(num);

            Button ok = new Button { Text = "확인", Left = 222, Top = 566, DialogResult = DialogResult.OK };
            Button cancel = new Button { Text = "취소", Left = 312, Top = 566, DialogResult = DialogResult.Cancel };
            Controls.Add(ok); Controls.Add(cancel);
            AcceptButton = ok; CancelButton = cancel;
            ClientSize = new Size(410, 606);

            btnLookup.Click += delegate { DoLookup(); };
            tbTarget.KeyDown += delegate (object s, KeyEventArgs e)
            {
                if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; DoLookup(); }   // 엔터는 조회 (창이 닫히지 않게)
            };
            tbTarget.TextChanged += delegate { UpdateState(); };
            tbTarget.Leave += delegate { if (tbTarget.Text != Target) tbTarget.Text = Target; };   // 전각 입력을 반각으로 바꿔 보여준다
            UpdateState();
        }

        // IP를 직접 입력하면 조회/DNS/저장 방식은 의미가 없으므로 끈다
        void UpdateState()
        {
            bool ip = IsIp;
            btnLookup.Enabled = !ip && Target.Length > 0;
            cmbDns.Enabled = !ip; rbDomain.Enabled = !ip; rbIps.Enabled = !ip; clbIps.Enabled = !ip;
            if (ip) { clbIps.Items.Clear(); lblLookup.ForeColor = SystemColors.GrayText; lblLookup.Text = "IP 주소(" + Target + ")로 인식했습니다. 조회 없이 이 IP가 그대로 규칙으로 추가됩니다."; }
        }

        void DoLookup()
        {
            string host = Target, srv = DnsServer;
            if (host.Length == 0 || IsIp) return;
            btnLookup.Enabled = false; lblLookup.ForeColor = SystemColors.GrayText; lblLookup.Text = "조회 중...";
            ThreadPool.QueueUserWorkItem(delegate
            {
                Stopwatch sw = Stopwatch.StartNew();
                string err;
                List<IPAddress> ips = DnsLookup.Resolve(host, srv, out err);
                sw.Stop();
                long ms = sw.ElapsedMilliseconds;
                try { BeginInvoke((MethodInvoker)delegate { ShowLookup(ips, srv, err, ms); }); }
                catch (InvalidOperationException) { }     // 창이 이미 닫힘
            });
        }

        void ShowLookup(List<IPAddress> ips, string srv, string err, long ms)
        {
            clbIps.Items.Clear();
            foreach (IPAddress ip in ips) clbIps.Items.Add(ip.ToString(), true);
            string via = srv.Length == 0 ? "시스템 DNS" : srv;
            if (ips.Count > 0)
            {
                lblLookup.ForeColor = Color.ForestGreen;
                lblLookup.Text = ips.Count + "개 IP · " + via + " · " + ms + "ms" + (err != null ? " · " + err : "");
            }
            else
            {
                lblLookup.ForeColor = Color.Firebrick;
                lblLookup.Text = (err ?? "조회 결과가 없습니다") + " (" + via + ")";
            }
            btnLookup.Enabled = !IsIp && Target.Length > 0;
        }

        void MoveItem(int dir)
        {
            int i = clb.SelectedIndex, j = i + dir;
            if (i < 0 || j < 0 || j >= clb.Items.Count) return;
            object ti = clb.Items[i], tj = clb.Items[j];
            bool ci = clb.GetItemChecked(i), cj = clb.GetItemChecked(j);
            clb.Items[i] = tj; clb.SetItemChecked(i, cj);
            clb.Items[j] = ti; clb.SetItemChecked(j, ci);
            clb.SelectedIndex = j;
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (DialogResult == DialogResult.OK)
            {
                Interfaces.Clear();
                foreach (int i in clb.CheckedIndices)
                {
                    string s = clb.Items[i].ToString();
                    Interfaces.Add(s.Substring(0, s.IndexOf("  [", StringComparison.Ordinal)));   // 첫 "  [" 기준: 뒤에 붙은 SSID에 "  ["가 있어도 안전
                }
                if (Target.Length == 0 || Interfaces.Count == 0)
                {
                    MessageBox.Show(this, "목적지를 입력하고 어댑터를 하나 이상 선택하세요.");
                    e.Cancel = true; return;
                }
                SelectedIps.Clear();
                if (SaveAsIps)
                {
                    foreach (int i in clbIps.CheckedIndices) SelectedIps.Add(clbIps.Items[i].ToString());
                    if (SelectedIps.Count == 0)
                    {
                        MessageBox.Show(this, "고정 규칙으로 저장할 IP가 없습니다. 먼저 'IP 조회'를 누르고 대상 IP를 체크하세요.");
                        e.Cancel = true; return;
                    }
                }
            }
            base.OnFormClosing(e);
        }
    }

    // ── 메인 창─────────────────────────────────────────────────
    public class MainForm : Form
    {
        readonly ThroughputMonitor mon;
        readonly Settings settings;
        readonly bool demo;      // --demo: 스크린샷용 가짜 연결/규칙 표시, 개인 정보(MAC) 가림, 설정 저장 안 함
        readonly TabControl tabs = new TabControl();
        readonly TabPage tabConn = new TabPage("연결"), tabGraph = new TabPage("송수신 그래프"),
            tabRules = new TabPage("라우팅 규칙"), tabSettings = new TabPage("설정");

        // 연결
        readonly DataGridView gridConn = NewGrid();
        readonly ComboBox cmbAdapter = new ComboBox();
        readonly CheckBox chkLoop = new CheckBox(), chkListen = new CheckBox();
        readonly Label lblCount = new Label();
        readonly System.Windows.Forms.Timer connTimer = new System.Windows.Forms.Timer();
        Dictionary<string, string> ruleByIp = new Dictionary<string, string>();

        // 그래프
        readonly GraphPanel graph;
        readonly ListView legend = new ListView();

        // 규칙
        readonly DataGridView gridRules = NewGrid();
        readonly Label lblInfo = new Label();
        readonly List<Button> ruleButtons = new List<Button>();

        public bool AllowExit;
        readonly Label statusLabel = new Label();

        public void SetStatus(string text, Color color)
        {
            statusLabel.Text = text; statusLabel.BackColor = color;
        }

        public MainForm(ThroughputMonitor monitor, Settings cfg, bool demoMode)
        {
            mon = monitor; settings = cfg; demo = demoMode;
            graph = new GraphPanel(mon);
            Text = "NetMonitor v" + System.Reflection.Assembly.GetExecutingAssembly().GetName().Version.ToString(3);
            Size = new Size(960, 600); StartPosition = FormStartPosition.CenterScreen;
            Font = SystemFonts.MessageBoxFont;

            BuildConnTab(); BuildGraphTab(); BuildRulesTab(); BuildSettingsTab();
            tabs.Dock = DockStyle.Fill;
            tabs.TabPages.AddRange(new TabPage[] { tabConn, tabGraph, tabRules, tabSettings });
            Controls.Add(tabs);

            // 하단 상태 표시줄: 트레이 아이콘과 같은 신호등 상태를 보여줌
            statusLabel.Dock = DockStyle.Bottom; statusLabel.Height = 26;
            statusLabel.TextAlign = ContentAlignment.MiddleLeft; statusLabel.Padding = new Padding(8, 0, 0, 0);
            statusLabel.ForeColor = Color.White; statusLabel.BackColor = Color.SeaGreen; statusLabel.Text = "상태 확인 중...";
            Controls.Add(statusLabel);

            connTimer.Interval = 3000;
            connTimer.Tick += delegate { if (Visible && tabs.SelectedTab == tabConn) RefreshConnections(); };
            connTimer.Start();
            tabs.SelectedIndexChanged += delegate
            {
                if (tabs.SelectedTab == tabConn) RefreshConnections();
                else if (tabs.SelectedTab == tabRules) RefreshRules();
                else if (tabs.SelectedTab == tabSettings) RefreshSettingsList();
            };
            VisibleChanged += delegate { if (Visible) { RefreshConnections(); RefreshThroughput(); } };
        }

        static DataGridView NewGrid()
        {
            DataGridView g = new DataGridView();
            g.Dock = DockStyle.Fill; g.ReadOnly = true; g.AllowUserToAddRows = false; g.AllowUserToDeleteRows = false;
            g.RowHeadersVisible = false; g.SelectionMode = DataGridViewSelectionMode.FullRowSelect; g.MultiSelect = false;
            g.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill; g.BackgroundColor = SystemColors.Window;
            g.BorderStyle = BorderStyle.None; g.AllowUserToResizeRows = false;
            return g;
        }

        // 창을 닫으면 종료하지 않고 트레이로 숨김
        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (!AllowExit && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); }
            base.OnFormClosing(e);
        }

        // ── 연결 탭 ──
        void BuildConnTab()
        {
            FlowLayoutPanel top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 34, Padding = new Padding(4, 4, 0, 0) };
            top.Controls.Add(new Label { Text = "어댑터:", AutoSize = true, Margin = new Padding(0, 5, 4, 0) });
            cmbAdapter.DropDownStyle = ComboBoxStyle.DropDownList; cmbAdapter.Width = 140;
            cmbAdapter.Items.Add("(전체)"); cmbAdapter.SelectedIndex = 0;
            cmbAdapter.SelectedIndexChanged += delegate { RefreshConnections(); };
            chkLoop.Text = "로컬(127.x) 연결 포함"; chkLoop.AutoSize = true; chkLoop.Margin = new Padding(12, 3, 0, 0);
            chkListen.Text = "수신 대기 포함"; chkListen.AutoSize = true; chkListen.Margin = new Padding(12, 3, 0, 0);
            chkLoop.CheckedChanged += delegate { RefreshConnections(); };
            chkListen.CheckedChanged += delegate { RefreshConnections(); };
            lblCount.AutoSize = true; lblCount.Margin = new Padding(16, 5, 0, 0);
            top.Controls.AddRange(new Control[] { cmbAdapter, chkLoop, chkListen, lblCount });

            foreach (string c in new string[] { "프로세스", "PID", "로컬 주소", "원격 주소", "상태", "어댑터", "적용 규칙" })
                gridConn.Columns.Add(c, c);
            gridConn.Columns[1].FillWeight = 40; gridConn.Columns[4].FillWeight = 60;
            tabConn.Controls.Add(gridConn); tabConn.Controls.Add(top);
        }

        public void RefreshConnections()
        {
            if (demo) { ShowDemoConnections(); return; }
            Dictionary<string, string> ipMap = new Dictionary<string, string>();
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
                foreach (UnicastIPAddressInformation u in n.GetIPProperties().UnicastAddresses)
                    if (u.Address.AddressFamily == AddressFamily.InterNetwork) ipMap[u.Address.ToString()] = n.Name;

            Dictionary<string, WlanInfo> wifi = Store.WifiByName();
            Dictionary<int, string> procs = new Dictionary<int, string>();
            foreach (Process p in Process.GetProcesses()) { procs[p.Id] = p.ProcessName; p.Dispose(); }

            bool loop = chkLoop.Checked, listen = chkListen.Checked;
            string filter = cmbAdapter.SelectedItem as string;
            List<object[]> rows = new List<object[]>();
            foreach (TcpRow r in Native.GetTcp())
            {
                bool est = r.State == 5, lis = r.State == 2;
                if (!(est || (listen && lis))) continue;
                string local = r.Local.ToString(), remote = r.Remote.ToString();
                if (!loop && (local.StartsWith("127.") || remote.StartsWith("127."))) continue;
                string ad;
                if (!ipMap.TryGetValue(local, out ad)) ad = "(전체/미지정)";
                if (ad[0] != '(' && !cmbAdapter.Items.Contains(ad)) cmbAdapter.Items.Add(ad);
                if (filter != null && filter != "(전체)" && ad != filter) continue;
                WlanInfo wi;
                string adShow = wifi.TryGetValue(ad, out wi) ? ad + " (" + wi.Ssid + ")" : ad;   // 어댑터 이름 뒤에 접속 중인 Wi-Fi 이름
                string pn, rule;
                procs.TryGetValue(r.Pid, out pn); ruleByIp.TryGetValue(remote, out rule);
                rows.Add(new object[] { pn, r.Pid, local + ":" + r.LocalPort, remote + ":" + r.RemotePort, r.StateName, adShow, rule });
            }
            rows.Sort(delegate (object[] a, object[] b)
            {
                int c = string.Compare((string)a[5], (string)b[5], StringComparison.OrdinalIgnoreCase);
                return c != 0 ? c : string.Compare((string)a[0], (string)b[0], StringComparison.OrdinalIgnoreCase);
            });

            int first = gridConn.FirstDisplayedScrollingRowIndex;
            gridConn.SuspendLayout(); gridConn.Rows.Clear();
            foreach (object[] row in rows) gridConn.Rows.Add(row);
            if (first > 0 && first < gridConn.Rows.Count) gridConn.FirstDisplayedScrollingRowIndex = first;
            gridConn.ResumeLayout();
            lblCount.Text = "연결 " + rows.Count + "개";
        }

        // ── 그래프 탭 ──
        void BuildGraphTab()
        {
            legend.Dock = DockStyle.Bottom; legend.Height = 120; legend.View = View.Details; legend.FullRowSelect = true;
            legend.Columns.Add("어댑터", 120); legend.Columns.Add("네트워크(SSID)", 140);
            legend.Columns.Add("↓ 수신", 100); legend.Columns.Add("↑ 송신", 100);
            legend.Columns.Add("누적 수신", 110); legend.Columns.Add("누적 송신", 110); legend.Columns.Add("설명", 300);
            legend.CheckBoxes = true;   // 체크한 어댑터만 그래프에 그린다
            legend.ItemChecked += delegate (object s, ItemCheckedEventArgs ev)
            {
                if (rebuildingLegend) return;   // 1초마다 표를 다시 만들 때 생기는 이벤트는 무시
                if (ev.Item.Checked) graph.Hidden.Remove(ev.Item.Text); else graph.Hidden.Add(ev.Item.Text);
                graph.Invalidate();
            };
            Panel bar = new Panel { Dock = DockStyle.Top, Height = 28 };
            Label note = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft,
                Text = "  실선 = 수신(↓), 점선 = 송신(↑) · 최근 60초 · 표에서 체크한 어댑터만 그래프에 표시" };
            Button hideAll = new Button { Text = "모두 숨김", Dock = DockStyle.Right, Width = 80 };
            Button showAll = new Button { Text = "모두 표시", Dock = DockStyle.Right, Width = 80 };
            hideAll.Click += delegate { foreach (string n in new List<string>(mon.Items.Keys)) graph.Hidden.Add(n); RefreshThroughput(); };
            showAll.Click += delegate { graph.Hidden.Clear(); RefreshThroughput(); };
            bar.Controls.Add(note); bar.Controls.Add(hideAll); bar.Controls.Add(showAll);
            graph.Dock = DockStyle.Fill;
            tabGraph.Controls.Add(graph); tabGraph.Controls.Add(bar); tabGraph.Controls.Add(legend);
        }

        // TrayApp의 1초 타이머가 샘플링 후 호출
        public void RefreshThroughput()
        {
            if (!Visible) return;
            rebuildingLegend = true;
            legend.BeginUpdate(); legend.Items.Clear();
            List<string> names = new List<string>(mon.Items.Keys); names.Sort(); names.Reverse();   // 내림차순: 가상 어댑터(VMware, vEthernet 등)가 아래로
            foreach (string name in names)
            {
                Series s = mon.Items[name];
                if (!s.Active || s.Rx.Count == 0) continue;
                ListViewItem it = new ListViewItem(name);
                it.Checked = !graph.Hidden.Contains(name);
                it.ForeColor = s.Color;
                it.SubItems.Add(s.Ssid ?? (s.Wireless ? "-" : "유선"));      // 접속 중인 Wi-Fi 이름
                it.SubItems.Add(Store.FormatRate(s.Rx[s.Rx.Count - 1]));
                it.SubItems.Add(Store.FormatRate(s.Tx[s.Tx.Count - 1]));
                it.SubItems.Add((s.TotalRx / 1048576.0).ToString("N1") + " MB");
                it.SubItems.Add((s.TotalTx / 1048576.0).ToString("N1") + " MB");
                it.SubItems.Add(s.Description);
                legend.Items.Add(it);
            }
            legend.EndUpdate();
            rebuildingLegend = false;
            if (tabs.SelectedTab == tabGraph) graph.Invalidate();
        }
        bool rebuildingLegend;

        // ── 설정 탭: 무료/유료 어댑터 ──
        readonly ListView lvAdapters = new ListView();
        readonly NumericUpDown numThreshold = new NumericUpDown();
        readonly Label lblSaved = new Label();
        bool loadingList;

        void BuildSettingsTab()
        {
            Label help = new Label
            {
                Dock = DockStyle.Top, Height = 48, Padding = new Padding(6, 6, 6, 0),
                Text = "체크한 어댑터 = 무료, 체크하지 않은 어댑터 = 유료입니다. 어댑터 이름(Wi-Fi 2, 3, 4...)은 바뀔 수 있어서 " +
                       "MAC 주소로 같은 장치를 찾습니다. 유료 어댑터로 임계 속도 이상 통신하면 트레이 아이콘이 빨갛게 바뀝니다."
            };
            lvAdapters.Dock = DockStyle.Fill; lvAdapters.View = View.Details;
            lvAdapters.CheckBoxes = true; lvAdapters.FullRowSelect = true;
            lvAdapters.Columns.Add("이름", 130); lvAdapters.Columns.Add("장치 설명", 300); lvAdapters.Columns.Add("MAC", 150);
            lvAdapters.Columns.Add("상태", 100); lvAdapters.Columns.Add("구분", 60);
            lvAdapters.Columns.Add("접속한 Wi-Fi(SSID)", 150);       // 맨 뒤에 둬서 '구분' 열 위치(SubItems[4])가 바뀌지 않게 함
            lvAdapters.ItemChecked += delegate (object s, ItemCheckedEventArgs e)
            {
                if (!loadingList) e.Item.SubItems[4].Text = e.Item.Checked ? "무료" : "유료";
            };

            FlowLayoutPanel bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 40, Padding = new Padding(6, 6, 0, 0) };
            bottom.Controls.Add(new Label { Text = "유료 판정 임계 속도 (KB/s):", AutoSize = true, Margin = new Padding(0, 6, 4, 0) });
            numThreshold.DecimalPlaces = 1; numThreshold.Minimum = 0; numThreshold.Maximum = 1000000;
            numThreshold.Increment = 1; numThreshold.Width = 80;
            bottom.Controls.Add(numThreshold);
            Button save = new Button { Text = "저장", Width = 80, Height = 26 };
            Button reload = new Button { Text = "되돌리기", Width = 80, Height = 26 };
            save.Click += delegate { SaveSettings(); };
            reload.Click += delegate { RefreshSettingsList(); lblSaved.Text = ""; };
            lblSaved.AutoSize = true; lblSaved.Margin = new Padding(8, 6, 0, 0);
            bottom.Controls.AddRange(new Control[] { save, reload, lblSaved });

            tabSettings.Controls.Add(lvAdapters); tabSettings.Controls.Add(help); tabSettings.Controls.Add(bottom);
        }

        string MacDisplay(string mac)
        {
            // 데모(스크린샷) 모드에서는 개인 식별 정보인 MAC 앞부분을 가림
            if (demo && mac != null && mac.Length >= 17) return "**-**-**-**-**-" + mac.Substring(15);
            return mac;
        }

        void AddAdapterRow(string name, string desc, string mac, string status, bool free, string ssid)
        {
            ListViewItem it = new ListViewItem(name);
            it.SubItems.Add(desc); it.SubItems.Add(MacDisplay(mac)); it.SubItems.Add(status);
            it.SubItems.Add(free ? "무료" : "유료");
            it.SubItems.Add(ssid ?? "-");
            it.Tag = new string[] { name, mac, desc };
            if (status != "연결됨") it.ForeColor = SystemColors.GrayText;
            it.Checked = free;
            lvAdapters.Items.Add(it);
        }

        public void SelectSettings()
        {
            tabs.SelectedTab = tabSettings;
            RefreshSettingsList();
        }

        public void RefreshSettingsList()
        {
            loadingList = true; lvAdapters.BeginUpdate(); lvAdapters.Items.Clear();
            List<FreeEntry> unmatched = new List<FreeEntry>(settings.FreeAdapters);
            Dictionary<string, WlanInfo> wifi = Store.WifiByName();
            foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
                    n.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                string mac = Store.MacOf(n), name = n.Name, desc = n.Description;
                if (demo && desc.StartsWith("TAP-Windows")) desc = "TAP-Windows Adapter V9";     // 스크린샷에 VPN 제품명이 드러나지 않게
                unmatched.RemoveAll(delegate (FreeEntry e) { return e.Matches(name, mac, desc); });
                WlanInfo wi;
                AddAdapterRow(name, desc, mac, n.OperationalStatus == OperationalStatus.Up ? "연결됨" : "끊김",
                    settings.IsFree(name, mac, desc), wifi.TryGetValue(name, out wi) ? wi.Ssid : null);
            }
            // 지금은 없지만 무료로 저장해 둔 어댑터(USB 동글을 뽑아둔 경우 등)도 목록에 유지
            foreach (FreeEntry e in unmatched) AddAdapterRow(e.Name, e.Description, e.Mac, "없음(저장됨)", true, null);
            numThreshold.Value = (decimal)Math.Min(settings.PaidThresholdKBps, 1000000);
            lvAdapters.EndUpdate(); loadingList = false;
        }

        void SaveSettings()
        {
            List<FreeEntry> list = new List<FreeEntry>();
            foreach (ListViewItem it in lvAdapters.Items)
            {
                if (!it.Checked) continue;
                string[] t = (string[])it.Tag;
                FreeEntry e = new FreeEntry(); e.Name = t[0]; e.Mac = t[1]; e.Description = t[2];
                list.Add(e);
            }
            settings.FreeAdapters = list;                         // TrayApp과 같은 객체라 바로 적용됨
            settings.PaidThresholdKBps = (double)numThreshold.Value;
            if (!demo) settings.Save();
            lblSaved.Text = "저장됨 (" + DateTime.Now.ToString("HH:mm:ss") + ") - 바로 적용됩니다";
        }

        // ── 데모 데이터 (--demo, README 스크린샷용. 문서용 예약 IP 사용) ──
        void ShowDemoConnections()
        {
            object[][] rows = {
                new object[] { "chrome", 4120, "172.16.12.20:51324", "198.51.100.10:443", "Established", "Wi-Fi 4 (Office-WiFi)", null },
                new object[] { "chrome", 4120, "172.16.12.20:51330", "198.51.100.24:443", "Established", "Wi-Fi 4 (Office-WiFi)", null },
                new object[] { "Teams", 8844, "172.16.12.20:51402", "203.0.113.5:443", "Established", "Wi-Fi 4 (Office-WiFi)", null },
                new object[] { "OneDrive", 6012, "172.16.12.20:51477", "198.51.100.88:443", "Established", "Wi-Fi 4 (Office-WiFi)", null },
                new object[] { "code", 7320, "172.16.12.20:51520", "203.0.113.41:443", "Established", "Wi-Fi 4 (Office-WiFi)", null },
                new object[] { "ssh", 9210, "192.168.0.20:52011", "203.0.113.10:22", "Established", "Wi-Fi (Home-5G)", "files.example.com" },
                new object[] { "rsync", 9288, "192.168.0.20:52140", "203.0.113.10:873", "Established", "Wi-Fi (Home-5G)", "files.example.com" },
            };
            gridConn.Rows.Clear();
            foreach (object[] r in rows) gridConn.Rows.Add(r);
            lblCount.Text = "연결 " + rows.Length + "개";
        }

        void ShowDemoRules()
        {
            gridRules.Rows.Clear();
            object[][] rows = {
                new object[] { "files.example.com", "203.0.113.10", "Wi-Fi (Home-5G) > 이더넷", 1, "-", "Wi-Fi (정상)" },
                new object[] { "app.example.org", "203.0.113.25 외 3개", "Wi-Fi (Home-5G)", 1, "8.8.8.8", "Wi-Fi (정상) · IP 4개" },
                new object[] { "cdn.example.net", "198.51.100.77", "Wi-Fi (Home-5G)", 1, "1.1.1.1", "Wi-Fi 4 (불일치)" },
            };
            foreach (object[] r in rows)
            {
                int i = gridRules.Rows.Add(r);
                bool ok = ((string)r[5]).Contains("(정상)");
                gridRules.Rows[i].Cells[5].Style.ForeColor = ok ? Color.ForestGreen : Color.Firebrick;
            }
            lblInfo.Text = "기본 인터페이스 고정: Wi-Fi 4\r\n자동 동기화: 설치됨 · 마지막 동기화 방금 전";
        }

        // ── 라우팅 규칙 탭 ──
        void BuildRulesTab()
        {
            FlowLayoutPanel top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 38, Padding = new Padding(4, 4, 0, 0),
                WrapContents = true, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink };   // 버튼이 많아 창이 좁으면 다음 줄로
            AddBtn(top, "규칙 추가", 90, OnAdd);
            AddBtn(top, "선택 삭제", 90, OnDelete);
            AddBtn(top, "지금 동기화", 100, delegate { RunTool("-Sync"); });
            AddBtn(top, "새로고침", 80, delegate { RefreshRules(); });
            AddBtn(top, "기본 인터페이스 고정", 150, OnSetDefault);
            AddBtn(top, "고정 해제", 80, delegate { RunTool("-ClearDefault"); });
            AddBtn(top, "선택 규칙 인터페이스 변경", 170, OnChangeRule);
            AddBtn(top, "전체 규칙 일괄 이동", 140, OnMoveAll);
            AddBtn(top, "규칙 내보내기", 110, OnExportRules);
            AddBtn(top, "규칙 불러오기", 110, OnImportRules);
            gridRules.CellDoubleClick += delegate (object s, DataGridViewCellEventArgs ev) { if (ev.RowIndex >= 0) OnChangeRule(s, EventArgs.Empty); };
            tip.SetToolTip(AddBtn(top, "자동 동기화 설치", 120, delegate { RunTool("-InstallTask"); }),
                "2분마다, 그리고 로그온·부팅 때마다 규칙을 자동으로 다시 적용하는 예약 작업을 등록합니다.\r\n" +
                "도메인 IP가 바뀌거나 다른 Wi-Fi로 옮겨 게이트웨이가 바뀌거나 어댑터가 재연결돼도 라우트가 맞춰집니다.\r\n" +
                "설치하지 않으면 규칙 추가·'지금 동기화'를 누를 때만 갱신됩니다. (관리자 권한 확인 1회)");
            tip.SetToolTip(AddBtn(top, "제거", 60, delegate { RunTool("-UninstallTask"); }),
                "자동 동기화 예약 작업만 삭제합니다. 규칙과 이미 만들어진 라우트는 그대로 남습니다.");

            foreach (string c in new string[] { "목적지", "IP", "인터페이스(우선순위)", "메트릭", "DNS", "실제 경로" }) gridRules.Columns.Add(c, c);
            gridRules.MultiSelect = true;   // Ctrl/Shift 클릭으로 여러 규칙 선택
            gridRules.Columns[4].FillWeight = 55;
            gridRules.Columns[3].FillWeight = 40;
            lblInfo.Dock = DockStyle.Bottom; lblInfo.Height = 48; lblInfo.Padding = new Padding(6, 6, 0, 0);
            tabRules.Controls.Add(gridRules); tabRules.Controls.Add(top); tabRules.Controls.Add(lblInfo);
        }

        readonly ToolTip tip = new ToolTip { AutoPopDelay = 30000, InitialDelay = 400 };

        Button AddBtn(FlowLayoutPanel p, string text, int w, EventHandler h)
        {
            Button b = new Button { Text = text, Width = w, Height = 26 };
            b.Click += h; ruleButtons.Add(b); p.Controls.Add(b);
            return b;
        }

        void SetBusy(bool busy)
        {
            Cursor = busy ? Cursors.WaitCursor : Cursors.Default;
            foreach (Button b in ruleButtons) b.Enabled = !busy;
        }

        // DNS/라우트 조회는 느릴 수 있어 백그라운드에서 수행. 시작 시에도 한 번 불러 '적용 규칙' 열을 채움.
        public void RefreshRules()
        {
            if (demo) { ShowDemoRules(); return; }
            ThreadPool.QueueUserWorkItem(delegate
            {
                List<Rule> rules = Store.LoadRulesWithStatus();
                string def = Store.DefaultInterface();
                string task = Store.AutoSyncStatus();
                Dictionary<string, WlanInfo> wifi = Store.WifiByName();
                try
                {
                    BeginInvoke((MethodInvoker)delegate
                    {
                        gridRules.Rows.Clear();
                        Dictionary<string, string> map = new Dictionary<string, string>();
                        foreach (Rule r in rules)
                        {
                            int i = gridRules.Rows.Add(r.Target, r.Ip, AliasText(r.Aliases, wifi), r.Metric,
                                r.Dns.Length > 0 ? r.Dns : "-", r.Actual);
                            gridRules.Rows[i].Cells[5].Style.ForeColor = r.Ok ? Color.ForestGreen : Color.Firebrick;
                            foreach (string ip in r.Ips) map[ip] = r.Target;     // 연결 탭 '적용 규칙' 열용
                        }
                        ruleByIp = map;
                        lblInfo.ForeColor = SystemColors.ControlText;
                        lblInfo.Text = (def != null ? "기본 인터페이스 고정: " + def : "기본 인터페이스 고정: 없음 (Windows 자동)")
                            + "\r\n자동 동기화: " + task;
                    });
                }
                catch (InvalidOperationException) { }   // 창 핸들이 아직 없거나 이미 닫힌 경우
            });
        }

        // 규칙의 어댑터 우선순위 목록 표시. 지금 Wi-Fi에 접속 중인 어댑터는 이름 뒤에 SSID를 붙인다: "Wi-Fi (Home-5G) > 이더넷"
        static string AliasText(List<string> aliases, Dictionary<string, WlanInfo> wifi)
        {
            List<string> parts = new List<string>();
            foreach (string a in aliases)
            {
                WlanInfo w;
                parts.Add(wifi.TryGetValue(a, out w) ? a + " (" + w.Ssid + ")" : a);
            }
            return string.Join(" > ", parts.ToArray());
        }

        // WifiRoute.ps1 실행(UAC 대기 포함)은 백그라운드에서
        void RunTool(string args) { RunTool(args, "처리 중... (관리자 권한 확인 창이 뜨면 승인해 주세요)"); }

        void RunTool(string args, string busyMsg)
        {
            SetBusy(true);
            lblInfo.ForeColor = Color.DarkOrange;
            lblInfo.Text = busyMsg;   // 작업이 끝나면 RefreshRules()가 원래 상태 문구로 덮어쓴다
            ThreadPool.QueueUserWorkItem(delegate
            {
                try { Store.RunRouteTool(args); } catch (Exception ex) { Store.LogError("WifiRoute.ps1 실행 실패", ex); }
                try { BeginInvoke((MethodInvoker)delegate { SetBusy(false); RefreshRules(); }); }
                catch (InvalidOperationException) { }
            });
        }

        void OnAdd(object s, EventArgs e)
        {
            using (AddRuleDialog d = new AddRuleDialog())
            {
                if (d.ShowDialog(this) != DialogResult.OK) return;
                // 고정 IP 모드: 체크한 IP들을 쉼표로 묶어 한 번에(관리자 권한 확인 1회) 추가
                // 도메인 모드: 도메인 하나를 추가하고, 지정한 DNS 서버는 규칙에 저장되어 동기화 때마다 쓰인다
                string target = d.SaveAsIps ? string.Join(",", d.SelectedIps.ToArray()) : d.Target;
                if (!Store.IsSafeArg(target) || (d.DnsServer.Length > 0 && !Store.IsSafeArg(d.DnsServer)))
                {
                    MessageBox.Show(this, "목적지나 DNS 서버에 사용할 수 없는 문자(따옴표 등)가 들어 있습니다.", "입력 확인",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                string args = "-AddTarget \"" + target + "\" -Interface \"" + string.Join(",", d.Interfaces.ToArray()) +
                              "\" -Metric " + d.Metric;
                if (!d.SaveAsIps && d.DnsServer.Length > 0) args += " -Dns \"" + d.DnsServer + "\"";
                RunTool(args);
            }
        }

        void OnDelete(object s, EventArgs e)
        {
            if (gridRules.SelectedRows.Count == 0) return;
            string t = Convert.ToString(gridRules.SelectedRows[0].Cells[0].Value);
            if (MessageBox.Show(this, "'" + t + "' 규칙을 삭제할까요?", "삭제 확인", MessageBoxButtons.YesNo,
                MessageBoxIcon.Question) != DialogResult.Yes) return;
            RunTool("-RemoveTarget \"" + t + "\"");
        }

        // 규칙을 JSON 파일로 저장 (다른 PC로 옮기거나 백업용)
        void OnExportRules(object s, EventArgs e)
        {
            using (SaveFileDialog dlg = new SaveFileDialog())
            {
                dlg.Title = "규칙 내보내기";
                dlg.Filter = "NetMonitor 규칙 (*.json)|*.json";
                dlg.FileName = "NetMonitor-rules-" + DateTime.Now.ToString("yyyyMMdd") + ".json";
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                string err;
                int n = Store.ExportRules(dlg.FileName, out err);
                if (n < 0) MessageBox.Show(this, err, "내보내기 실패", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                else MessageBox.Show(this, "규칙 " + n + "개를 내보냈습니다.\r\n" + dlg.FileName, "내보내기 완료", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
        }

        // 내보낸 규칙 파일 불러오기: 예=병합(같은 목적지는 덮어씀), 아니오=전체 바꾸기(파일에 없는 기존 규칙은 삭제)
        void OnImportRules(object s, EventArgs e)
        {
            using (OpenFileDialog dlg = new OpenFileDialog())
            {
                dlg.Title = "규칙 불러오기";
                dlg.Filter = "NetMonitor 규칙 (*.json)|*.json|모든 파일 (*.*)|*.*";
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                string err;
                int n = Store.ValidateRulesFile(dlg.FileName, out err);
                if (n < 0) { MessageBox.Show(this, err, "불러오기 실패", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                if (n == 0) { MessageBox.Show(this, "파일에 규칙이 없습니다.", "불러오기", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                DialogResult r = MessageBox.Show(this, "규칙 " + n + "개를 불러옵니다.\r\n\r\n[예] 병합: 같은 목적지는 덮어쓰고, 나머지 기존 규칙은 유지\r\n[아니오] 전체 바꾸기: 파일에 없는 기존 규칙은 삭제\r\n[취소] 중단",
                    "불러오기 방식", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
                if (r == DialogResult.Cancel) return;
                RunTool("-ImportRules \"" + dlg.FileName + "\" -ImportMode " + (r == DialogResult.Yes ? "merge" : "replace"),
                    "규칙 " + n + "개 불러오는 중... (관리자 권한 확인 창이 뜨면 승인해 주세요)");
            }
        }

        // 선택한 규칙 하나의 인터페이스를 바꾼다 (행 더블클릭 또는 버튼)
        void OnChangeRule(object s, EventArgs e)
        {
            if (gridRules.SelectedRows.Count == 0 && gridRules.CurrentRow != null) gridRules.CurrentRow.Selected = true;
            if (gridRules.SelectedRows.Count == 0) return;
            List<string> targets = new List<string>();
            foreach (DataGridViewRow row in gridRules.SelectedRows) targets.Add(Convert.ToString(row.Cells[0].Value));
            string title = targets.Count == 1 ? "'" + targets[0] + "' 규칙의 인터페이스" : "선택한 규칙 " + targets.Count + "개의 인터페이스";
            using (RuleDialog d = new RuleDialog(title, true, true))
            {
                if (d.ShowDialog(this) != DialogResult.OK) return;
                RunTool("-SetRuleInterface \"" + string.Join("|", targets.ToArray()) + "\" -Interface \"" + d.Interfaces[0] + "\"",
                    "규칙 " + targets.Count + "개를 '" + d.Interfaces[0] + "'(으)로 변경 중... (관리자 권한 확인 창이 뜨면 승인해 주세요)");
            }
        }

        // 저장된 모든 규칙의 인터페이스를 선택한 하나로 한 번에 교체 (예: 유선 이더넷 3 연결 시)
        void OnMoveAll(object s, EventArgs e)
        {
            using (RuleDialog d = new RuleDialog("모든 규칙을 보낼 인터페이스", true, true))
            {
                if (d.ShowDialog(this) != DialogResult.OK) return;
                string target = d.Interfaces[0];
                if (MessageBox.Show(this, "저장된 모든 규칙(" + gridRules.Rows.Count + "개)의 인터페이스를\r\n'" + target +
                    "'(으)로 바꿀까요?\r\n(기존 인터페이스 우선순위는 사라집니다)", "일괄 이동 확인",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                RunTool("-MoveAllTo \"" + target + "\"",
                    "모든 규칙을 '" + target + "'(으)로 변경 중... (관리자 권한 확인 창이 뜨면 승인해 주세요)");
            }
        }

        void OnSetDefault(object s, EventArgs e)
        {
            using (RuleDialog d = new RuleDialog("기본 인터페이스 고정", true, true))
            {
                if (d.ShowDialog(this) != DialogResult.OK) return;
                RunTool("-SetDefault \"" + d.Interfaces[0] + "\"");
            }
        }
    }
}

