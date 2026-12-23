//go:build windows

package main

import "os/exec"

func setupCmd(cmd *exec.Cmd) {}

func killCmd(cmd *exec.Cmd, force bool) {
	if cmd == nil || cmd.Process == nil {
		return
	}
	_ = cmd.Process.Kill()
}
