package main

import (
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// Library 候选 IP 库。第三方库只作候选池，最终以本机实测为准，界面逐个标注来源。
type Library struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Note string `json:"note"`
	URL  string `json:"-"`
}

var Libraries = []Library{
	{ID: "official", Name: "Cloudflare 官方网段", Note: "内置 ip.txt，默认"},
	{ID: "ipdb", Name: "IPDB 最佳 CF", Note: "ymyuuu/IPDB", URL: "https://raw.githubusercontent.com/ymyuuu/IPDB/main/bestcf.txt"},
	{ID: "svip", Name: "SVIP-S 高速优选", Note: "陕西移动环境测得，仅作候选", URL: "https://raw.githubusercontent.com/svip-s/cloudflare_ip/main/best_ips.txt"},
	{ID: "lancelot", Name: "LancelotRar 电信前100", Note: "电信环境扫描", URL: "https://raw.githubusercontent.com/LancelotRar/best-cf-ips/main/best-cf-ip-scanned-top100.txt"},
	{ID: "cleanip", Name: "CleanIP 三网聚合", Note: "电信/联通/移动聚合", URL: "https://cleanip.io/api/cf-best-ip?format=txt"},
	{ID: "hubbylei", Name: "Hubbylei 精选", Note: "社区精选", URL: "https://raw.githubusercontent.com/hubbylei/bestcf/main/bestcf.txt"},
	{ID: "ahang", Name: "阿杭优选", Note: "社区优选", URL: "https://raw.githubusercontent.com/ahang39/router/main/all.txt"},
	{ID: "cfnew", Name: "CFnew ProxyIP 实测库", Note: "量大，自动等距抽样", URL: "https://raw.githubusercontent.com/byJoey/cfnew-ipdb/main/all.txt"},
}

var ipRe = regexp.MustCompile(`\b(?:\d{1,3}\.){3}\d{1,3}(?:/\d{1,2})?\b`)

// buildCandidateFile 合并所选库去重写候选文件；拉取失败的库跳过并在返回值里说明。
func buildCandidateFile(ids []string, officialPath, dataDir string) (string, string, error) {
	if len(ids) == 0 {
		ids = []string{"official"}
	}
	seen := map[string]bool{}
	var lines []string
	var notes []string
	client := &http.Client{Timeout: 20 * time.Second}
	for _, id := range ids {
		var lib *Library
		for i := range Libraries {
			if Libraries[i].ID == id {
				lib = &Libraries[i]
				break
			}
		}
		if lib == nil {
			continue
		}
		var text string
		if lib.URL == "" {
			b, err := os.ReadFile(officialPath)
			if err != nil {
				notes = append(notes, lib.Name+" 读取失败")
				continue
			}
			text = string(b)
		} else {
			resp, err := client.Get(lib.URL)
			if err != nil || resp.StatusCode != 200 {
				notes = append(notes, lib.Name+" 拉取失败已跳过")
				if resp != nil {
					resp.Body.Close()
				}
				continue
			}
			b, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
			resp.Body.Close()
			if err != nil {
				notes = append(notes, lib.Name+" 拉取失败已跳过")
				continue
			}
			text = string(b)
		}
		count := 0
		for _, m := range ipRe.FindAllString(text, -1) {
			if !seen[m] {
				seen[m] = true
				lines = append(lines, m)
				count++
			}
		}
		notes = append(notes, fmt.Sprintf("%s %d 条", lib.Name, count))
	}
	if len(lines) == 0 {
		return "", strings.Join(notes, "；"), fmt.Errorf("候选 IP 为空")
	}
	const maxCandidates = 20000
	if len(lines) > maxCandidates {
		step := float64(len(lines)) / maxCandidates
		sampled := make([]string, 0, maxCandidates)
		for i := 0; i < maxCandidates; i++ {
			sampled = append(sampled, lines[int(float64(i)*step)])
		}
		lines = sampled
		notes = append(notes, "总量超上限已等距抽样到 20000")
	}
	sort.Strings(lines)
	path := filepath.Join(dataDir, "candidates.txt")
	if err := os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0o644); err != nil {
		return "", "", err
	}
	return path, strings.Join(notes, "；"), nil
}
