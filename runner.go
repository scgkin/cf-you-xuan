package main

import (
	"bufio"
	"encoding/csv"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
		"time"
)

// Preset 三档预置。严选参数来自用户既有标准，未经四川电信实测校准，界面明示。
type Preset struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Desc   string `json:"desc"`
	Args   []string
	Params Params `json:"params"`
}

type Params struct {
	Concurrency int     `json:"concurrency"` // -n
	Tries       int     `json:"tries"`       // -t
	LatencyMax  int     `json:"latencyMax"`  // -tl
	LatencyMin  int     `json:"latencyMin"`  // -tll
	LossMax     float64 `json:"lossMax"`     // -tlr
	SpeedMin    float64 `json:"speedMin"`    // -sl
	Count       int     `json:"count"`       // -dn
	Duration    int     `json:"duration"`    // -dt
}

func (p Params) args() []string {
	return []string{
		"-n", strconv.Itoa(p.Concurrency),
		"-t", strconv.Itoa(p.Tries),
		"-tl", strconv.Itoa(p.LatencyMax),
		"-tll", strconv.Itoa(p.LatencyMin),
		"-tlr", strconv.FormatFloat(p.LossMax, 'f', 2, 64),
		"-sl", strconv.FormatFloat(p.SpeedMin, 'f', 2, 64),
		"-dn", strconv.Itoa(p.Count),
		"-dt", strconv.Itoa(p.Duration),
		"-p", "0",
	}
}

func (p *Params) clamp() {
	p.Concurrency = clampInt(p.Concurrency, 50, 1000)
	p.Tries = clampInt(p.Tries, 1, 20)
	p.LatencyMax = clampInt(p.LatencyMax, 20, 9999)
	p.LatencyMin = clampInt(p.LatencyMin, 0, 100)
	if p.LossMax < 0 {
		p.LossMax = 0
	}
	if p.LossMax > 1 {
		p.LossMax = 1
	}
	if p.SpeedMin < 0 {
		p.SpeedMin = 0
	}
	if p.SpeedMin > 100 {
		p.SpeedMin = 100
	}
	p.Count = clampInt(p.Count, 1, 100)
	p.Duration = clampInt(p.Duration, 3, 30)
}

func clampInt(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

var Presets = []Preset{
	{ID: "fast", Name: "快速", Desc: "先拿到一批可用 IP，日常随手测", Params: Params{Concurrency: 200, Tries: 4, LatencyMax: 200, LatencyMin: 5, LossMax: 0.20, SpeedMin: 0, Count: 10, Duration: 8}},
	{ID: "strict", Name: "严选", Desc: "延迟≤100ms、零丢包、速度≥5MB/s，可能较慢或无结果", Params: Params{Concurrency: 500, Tries: 10, LatencyMax: 100, LatencyMin: 5, LossMax: 0, SpeedMin: 5, Count: 20, Duration: 10}},
	{ID: "deep", Name: "深度", Desc: "更多候选、更长下载测速，重要节点细筛", Params: Params{Concurrency: 500, Tries: 10, LatencyMax: 150, LatencyMin: 5, LossMax: 0, SpeedMin: 3, Count: 30, Duration: 15}},
}

type Result struct {
	IP      string  `json:"ip"`
	Sent    int     `json:"sent"`
	Recv    int     `json:"recv"`
	Loss    float64 `json:"loss"`
	Latency float64 `json:"latency"`
	Speed   float64 `json:"speed"`
	Colo    string  `json:"colo"`
}

type RunState struct {
	Running   bool     `json:"running"`
	Stage     string   `json:"stage"` // idle/latency/download/done/cancelled/error
	Current   int      `json:"current"`
	Total     int      `json:"total"`
	Available int      `json:"available"`
	Preset    string   `json:"preset"`
	StartedAt int64    `json:"startedAt"`
	Elapsed   int      `json:"elapsed"`
	Message   string   `json:"message"`
	Results   []Result `json:"results"`
	ProxyWarn bool     `json:"proxyWarn"`
	LogTail   []string `json:"logTail"`
}

type Runner struct {
	cfstPath string
	ipPath   string
	dataDir  string
	store    *Store

	mu     sync.Mutex
	state  RunState
	cmd    *exec.Cmd
	cancel bool
}

func NewRunner(cfstPath, ipPath, dataDir string, store *Store) *Runner {
	return &Runner{cfstPath: cfstPath, ipPath: ipPath, dataDir: dataDir, store: store,
		state: RunState{Stage: "idle", Results: []Result{}, LogTail: []string{}}}
}

func (r *Runner) Running() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.state.Running
}

func (r *Runner) Snapshot() RunState {
	r.mu.Lock()
	defer r.mu.Unlock()
	s := r.state
	if s.Running && s.StartedAt > 0 {
		s.Elapsed = int(time.Since(time.Unix(s.StartedAt, 0)).Seconds())
	}
	return s
}

func (r *Runner) Start(presetID string, params Params) error {
	r.mu.Lock()
	if r.state.Running {
		r.mu.Unlock()
		return fmt.Errorf("已有测速在运行")
	}
	params.clamp()
	runID := time.Now().Format("20060102-150405")
	runDir := filepath.Join(r.dataDir, "runs", runID)
	if err := os.MkdirAll(runDir, 0o755); err != nil {
		r.mu.Unlock()
		return err
	}
	resultPath := filepath.Join(runDir, "result.csv")
	args := append(params.args(), "-f", r.ipPath, "-o", resultPath)
	cmd := exec.Command(r.cfstPath, args...)
	cmd.Dir = runDir
	cmd.Env = cleanEnv()
	setupCmd(cmd)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		r.mu.Unlock()
		return err
	}
	cmd.Stderr = cmd.Stdout
	if err := cmd.Start(); err != nil {
		r.mu.Unlock()
		return fmt.Errorf("启动 cfst 失败: %w", err)
	}
	r.cmd = cmd
	r.cancel = false
	r.state = RunState{Running: true, Stage: "latency", Preset: presetID,
		StartedAt: time.Now().Unix(), Results: []Result{}, LogTail: []string{},
		Message: "正在测延迟…"}
	r.mu.Unlock()

	go r.collect(cmd, stdout, runID, presetID, params, resultPath)
	return nil
}

func (r *Runner) collect(cmd *exec.Cmd, stdout io.Reader, runID, presetID string, params Params, resultPath string) {
	reader := bufio.NewReader(stdout)
	var buf []byte
	tmp := make([]byte, 4096)
	for {
		n, err := reader.Read(tmp)
		if n > 0 {
			buf = append(buf, tmp[:n]...)
			for {
				idx := indexSep(buf)
				if idx < 0 {
					break
				}
				line := string(buf[:idx])
				buf = buf[idx+1:]
				r.onLine(line)
			}
		}
		if err != nil {
			break
		}
	}
	if len(buf) > 0 {
		r.onLine(string(buf))
	}
	waitErr := cmd.Wait()

	r.mu.Lock()
	cancelled := r.cancel
	r.cmd = nil
	r.state.Running = false
	r.mu.Unlock()

	results, parseErr := ParseCSV(resultPath)
	r.mu.Lock()
	defer r.mu.Unlock()
	switch {
	case cancelled:
		r.state.Stage = "cancelled"
		r.state.Message = "已取消，本次结果不计入历史"
	case waitErr != nil:
		r.state.Stage = "error"
		r.state.Message = "测速核心异常退出：" + waitErr.Error()
	case parseErr != nil:
		r.state.Stage = "error"
		r.state.Message = "没有读到有效结果（条件可能太严，或网络不通）"
	case len(results) == 0:
		r.state.Stage = "done"
		r.state.Results = []Result{}
		r.state.Message = "测完了，但没有 IP 达到这一档条件，换快速档或放宽条件再测"
	default:
		r.state.Stage = "done"
		r.state.Results = results
		r.state.ProxyWarn = proxySuspect(results)
		r.state.Message = fmt.Sprintf("测完，共 %d 个达标 IP", len(results))
		r.store.Add(HistoryEntry{
			ID: runID, Time: time.Now().Unix(), Preset: presetID,
			Params: params, Results: results, ProxyWarn: r.state.ProxyWarn,
		})
	}
}

func (r *Runner) Cancel() {
	r.mu.Lock()
	cmd := r.cmd
	if cmd != nil {
		r.cancel = true
	}
	r.mu.Unlock()
	if cmd == nil || cmd.Process == nil {
		return
	}
	killCmd(cmd, false)
	go func() {
		time.Sleep(3 * time.Second)
		r.mu.Lock()
		still := r.cmd == cmd && r.state.Running
		r.mu.Unlock()
		if still {
			killCmd(cmd, true)
		}
	}()
}

var (
	ansiRe  = regexp.MustCompile("\x1b\\[[0-9;]*[A-Za-z]")
	progRe  = regexp.MustCompile(`(\d+)\s*/\s*(\d+)`)
	availRe = regexp.MustCompile(`可用[:：]\s*(\d+)`)
)

func (r *Runner) onLine(raw string) {
	line := strings.TrimSpace(ansiRe.ReplaceAllString(raw, ""))
	if line == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.state.Running {
		return
	}
	if strings.Contains(line, "开始延迟测速") {
		r.state.Stage = "latency"
		r.state.Message = "正在测延迟…"
	}
	if strings.Contains(line, "开始下载测速") {
		r.state.Stage = "download"
		r.state.Message = "正在测下载速度…"
		r.state.Current, r.state.Total = 0, 0
	}
	if m := progRe.FindStringSubmatch(line); m != nil {
		r.state.Current, _ = strconv.Atoi(m[1])
		r.state.Total, _ = strconv.Atoi(m[2])
	}
	if m := availRe.FindStringSubmatch(line); m != nil {
		r.state.Available, _ = strconv.Atoi(m[1])
	}
	r.state.LogTail = append(r.state.LogTail, line)
	if len(r.state.LogTail) > 30 {
		r.state.LogTail = r.state.LogTail[len(r.state.LogTail)-30:]
	}
}

func indexSep(b []byte) int {
	for i, c := range b {
		if c == '\n' || c == '\r' {
			return i
		}
	}
	return -1
}

// cleanEnv 去掉代理环境变量，减少测速被代理带偏的机会（系统代理/TUN 仍需用户手动关）。
func cleanEnv() []string {
	drop := map[string]bool{
		"HTTP_PROXY": true, "HTTPS_PROXY": true, "ALL_PROXY": true,
		"http_proxy": true, "https_proxy": true, "all_proxy": true,
	}
	var env []string
	for _, kv := range os.Environ() {
		k := kv[:strings.IndexByte(kv, '=')]
		if !drop[k] {
			env = append(env, kv)
		}
	}
	return env
}

// proxySuspect 平均延迟异常低是走代理的强信号（原项目 README 明示 0.xx）。
func proxySuspect(results []Result) bool {
	if len(results) == 0 {
		return false
	}
	low := 0
	for _, res := range results {
		if res.Latency < 5 {
			low++
		}
	}
	return low*2 >= len(results)
}

func ParseCSV(path string) ([]Result, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	rows, err := csv.NewReader(f).ReadAll()
	if err != nil {
		return nil, err
	}
	if len(rows) < 1 || !strings.Contains(rows[0][0], "IP") {
		return nil, fmt.Errorf("结果文件格式不对")
	}
	var out []Result
	for _, row := range rows[1:] {
		if len(row) < 7 {
			continue
		}
		res := Result{IP: strings.TrimSpace(row[0]), Colo: strings.TrimSpace(row[6])}
		res.Sent, _ = strconv.Atoi(strings.TrimSpace(row[1]))
		res.Recv, _ = strconv.Atoi(strings.TrimSpace(row[2]))
		res.Loss, _ = strconv.ParseFloat(strings.TrimSpace(row[3]), 64)
		res.Latency, _ = strconv.ParseFloat(strings.TrimSpace(row[4]), 64)
		res.Speed, _ = strconv.ParseFloat(strings.TrimSpace(row[5]), 64)
		if res.IP != "" {
			out = append(out, res)
		}
	}
	return out, nil
}
