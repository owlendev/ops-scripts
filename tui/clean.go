package main

import tea "github.com/charmbracelet/bubbletea"

// newClean shows what takes disk space (checks/clean.sh, which changes nothing without
// --yes), then, after Enter, asks before cleaning.
func newClean(r *Repo) page {
	look := step{Args: []string{"bash", r.path("checks", "clean.sh")}, Env: append(r.Env(), "OPS_UI=1")}
	return newRun("Clean up disk space: what takes space", []step{look}, func(ok bool) tea.Cmd {
		if !ok {
			return nil
		}
		return push(newConfirmPage("Clean up disk space",
			"Removes Docker build cache unused for 7 days and images with no name (left over from\n"+
				"updates), apt's download cache, packages nothing needs any more, and the system log\n"+
				"beyond 200 MB.\n\n"+
				"Never touched: Docker volumes (databases, uploads), tagged images, your files.",
			"Clean now", func() tea.Cmd {
				clean := step{Args: []string{"bash", r.path("checks", "clean.sh"), "--yes"}, Env: r.Env()}
				return push(newRun("Clean up disk space", []step{clean}, nil))
			}))
	})
}
