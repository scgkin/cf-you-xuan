package main

import (
	"context"
	"embed"
	"fmt"
	"os"
	"path/filepath"
	"runtime"

	"github.com/wailsapp/wails/v2"
	"github.com/wailsapp/wails/v2/pkg/options"
	"github.com/wailsapp/wails/v2/pkg/options/assetserver"
	wruntime "github.com/wailsapp/wails/v2/pkg/runtime"
)

// CF优选：我们自己的图形壳子。测速核心是 XIU2/CloudflareSpeedTest 官方二进制
// （GPL-3.0，源仓库 github.com/XIU2/CloudflareSpeedTest），未修改、原样内置；
// 构建方式借鉴 sinspired/CloudflareBestIP 的三端发布工作流（Wails 一套代码出桌面端）。

//go:embed all:frontend/dist
var assets embed.FS

//go:embed assets/cfst.bin
var cfstBin []byte

//go:embed assets/ip.txt
var ipTxt []byte

type App struct {
	ctx    context.Context
	runner *Runner
	store  *Store
	data   string
	ipPath string
}

func dataDir() string {
	home, _ := os.UserHomeDir()
	var dir string
	switch runtime.GOOS {
	case "darwin":
		dir = filepath.Join(home, "Library", "Application Support", "CFYouXuan")
	case "windows":
		dir = filepath.Join(os.Getenv("AppData"), "CFYouXuan")
	default:
		dir = filepath.Join(home, ".cfyouxuan")
	}
	_ = os.MkdirAll(dir, 0o755)
	return dir
}

func extractCore(dir string) (string, string, error) {
	name := "cfst"
	if runtime.GOOS == "windows" {
		name = "cfst.exe"
	}
	core := filepath.Join(dir, name)
	if len(cfstBin) == 0 {
		return "", "", fmt.Errorf("内置测速核心缺失")
	}
	if err := os.WriteFile(core, cfstBin, 0o755); err != nil {
		return "", "", err
	}
	ip := filepath.Join(dir, "ip.txt")
	if err := os.WriteFile(ip, ipTxt, 0o644); err != nil {
		return "", "", err
	}
	return core, ip, nil
}

func (a *App) startup(ctx context.Context) { a.ctx = ctx }

func (a *App) Presets() []Preset     { return Presets }
func (a *App) Libraries() []Library  { return Libraries }
func (a *App) State() RunState       { return a.runner.Snapshot() }
func (a *App) Cancel()               { a.runner.Cancel() }
func (a *App) History() []HistoryEntry {
	return a.store.List()
}
func (a *App) ClearHistory() { a.store.Clear() }

// Start 合并候选库后启动测速，返回候选说明。
func (a *App) Start(presetID string, params Params, libIDs []string) (string, error) {
	path, note, err := buildCandidateFile(libIDs, a.ipPath, a.data)
	if err != nil {
		return note, err
	}
	a.runner.ipPath = path
	if err := a.runner.Start(presetID, params); err != nil {
		return note, err
	}
	return note, nil
}

// SaveText 导出结果到用户选择的文件。
func (a *App) SaveText(filename, content string) (string, error) {
	path, err := wruntime.SaveFileDialog(a.ctx, wruntime.SaveDialogOptions{
		DefaultFilename: filename,
		Title:           "导出结果",
	})
	if err != nil || path == "" {
		return "", err
	}
	return path, os.WriteFile(path, []byte(content), 0o644)
}

func main() {
	dir := dataDir()
	core, ip, err := extractCore(dir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	store := NewStore(dir)
	app := &App{runner: NewRunner(core, ip, dir, store), store: store, data: dir, ipPath: ip}
	err = wails.Run(&options.App{
		Title:     "CF优选",
		Width:     1080,
		Height:    760,
		MinWidth:  860,
		MinHeight: 600,
		AssetServer: &assetserver.Options{
			Assets: assets,
		},
		OnStartup: app.startup,
		Bind:      []interface{}{app},
	})
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
