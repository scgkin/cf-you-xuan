//go:build darwin && macfallback

package main

// Mac 版在 Linux runner 上交叉编译（GitHub 免费 macOS runner 长期抢不到机器时
// 的备选构建）：纯 Go 无 cgo，本机起本地服务并用系统浏览器打开界面，
// 功能与 Wails 版共用同一套 App 逻辑。仅监听 127.0.0.1 随机端口。

import (
	"encoding/json"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func saveTextImpl(a *App, filename, content string) (string, error) {
	home, _ := os.UserHomeDir()
	path := filepath.Join(home, "Downloads", filepath.Base(filename))
	return path, os.WriteFile(path, []byte(content), 0o644)
}

const shim = `<script>
window.go={main:{App:new Proxy({},{get:(t,m)=>async(...args)=>{
  const r=await fetch("/api/"+m,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(args)});
  const j=await r.json(); if(j.error) throw new Error(j.error); return j.result;
}})}};
</script>`

func main() {
	app, err := newApp()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	sub, _ := fs.Sub(assets, "frontend/dist")
	index, _ := fs.ReadFile(sub, "index.html")
	page := strings.Replace(string(index), "</head>", shim+"</head>", 1)

	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, page)
	})
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		method := strings.TrimPrefix(r.URL.Path, "/api/")
		var args []json.RawMessage
		_ = json.NewDecoder(r.Body).Decode(&args)
		var result interface{}
		var err error
		switch method {
		case "Presets":
			result = app.Presets()
		case "Libraries":
			result = app.Libraries()
		case "State":
			result = app.State()
		case "Cancel":
			app.Cancel()
		case "History":
			result = app.History()
		case "ClearHistory":
			app.ClearHistory()
		case "Start":
			var presetID string
			var params Params
			var libIDs []string
			if len(args) == 3 {
				_ = json.Unmarshal(args[0], &presetID)
				_ = json.Unmarshal(args[1], &params)
				_ = json.Unmarshal(args[2], &libIDs)
			}
			result, err = app.Start(presetID, params, libIDs)
		case "SaveText":
			var filename, content string
			if len(args) == 2 {
				_ = json.Unmarshal(args[0], &filename)
				_ = json.Unmarshal(args[1], &content)
			}
			result, err = app.SaveText(filename, content)
		default:
			err = fmt.Errorf("unknown method %s", method)
		}
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			_ = json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]interface{}{"result": result})
	})

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	url := "http://" + ln.Addr().String() + "/"
	fmt.Println("CF优选已启动:", url)
	_ = exec.Command("open", url).Start()
	_ = http.Serve(ln, mux)
}
