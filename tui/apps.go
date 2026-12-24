package main

// Apps: a front end for the ops-app command on a machine with the app-proxy module:
// add apps, deploy your own from Git, update, roll back, name things, back up and
// restore, check everything. The work is done by ops-app; its output streams into
// the run page. Where app-proxy isn't installed, the page offers to install it.
// `ops-app` with no arguments opens the UI here (ops --page apps).

import (
	"bufio"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	tea "github.com/charmbracelet/bubbletea"
	"github.com/charmbracelet/huh"
)

const opsAppBin = "/usr/local/bin/ops-app"

func hasOpsApp() bool { return fileExists(opsAppBin) && fileExists("/etc/ops-app.env") }

func opsAppConf() map[string]string {
	cfg := map[string]string{}
	fh, err := os.Open("/etc/ops-app.env")
	if err != nil {
		return cfg
	}
	defer fh.Close()
	sc := bufio.NewScanner(fh)
	for sc.Scan() {
		if k, v, ok := strings.Cut(sc.Text(), "="); ok && !strings.HasPrefix(k, "#") {
			cfg[k] = v
		}
	}
	return cfg
}

// listApps returns the app folders (those with a compose file).
func listApps() []string {
	dir := opsAppConf()["APPS_DIR"]
	if dir == "" {
		return nil
	}
	entries, _ := os.ReadDir(dir)
	var apps []string
	for _, e := range entries {
		if !e.IsDir() || strings.HasPrefix(e.Name(), "_") || strings.HasPrefix(e.Name(), ".") {
			continue
		}
		for _, f := range []string{"compose.yml", "compose.yaml", "docker-compose.yml", "docker-compose.yaml"} {
			if fileExists(filepath.Join(dir, e.Name(), f)) {
				apps = append(apps, e.Name())
				break
			}
		}
	}
	sort.Strings(apps)
	return apps
}

func gitApps() []string {
	meta := filepath.Join(opsAppConf()["APPS_DIR"], ".meta")
	var out []string
	for _, a := range listApps() {
		if data, err := os.ReadFile(filepath.Join(meta, a+".env")); err == nil && strings.Contains(string(data), "GIT_URL=") {
			out = append(out, a)
		}
	}
	return out
}

// autoOn says whether an app updates by itself (ops-app auto <name> on).
func autoOn(app string) bool {
	data, err := os.ReadFile(filepath.Join(opsAppConf()["APPS_DIR"], ".meta", app+".env"))
	return err == nil && strings.Contains("\n"+string(data), "\nAUTO=on\n")
}

// nextcloudApps returns the apps whose compose.yml runs a nextcloud image.
func nextcloudApps() []string {
	dir := opsAppConf()["APPS_DIR"]
	var out []string
	for _, a := range listApps() {
		if data, err := os.ReadFile(filepath.Join(dir, a, "compose.yml")); err == nil && nextcloudImage.Match(data) {
			out = append(out, a)
		}
	}
	return out
}

var nextcloudImage = regexp.MustCompile(`(?m)^\s*image:\s*["']?(docker\.io/)?(library/)?nextcloud:`)

// templates returns the ready-made app templates, their notes, and their question
// (template.conf ASK="KEY|Question", answered through OPS_APP_ANSWER).
func templates() (names []string, notes, asks map[string]string) {
	dir := opsAppConf()["TEMPLATES_DIR"]
	notes, asks = map[string]string{}, map[string]string{}
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if !e.IsDir() || e.Name() == "basic" {
			continue
		}
		names = append(names, e.Name())
		if data, err := os.ReadFile(filepath.Join(dir, e.Name(), "template.conf")); err == nil {
			for _, l := range strings.Split(string(data), "\n") {
				if v, ok := strings.CutPrefix(l, "NOTE="); ok {
					notes[e.Name()] = strings.Trim(v, `"'`)
				}
				if v, ok := strings.CutPrefix(l, "ASK="); ok {
					asks[e.Name()] = strings.Trim(v, `"'`)
				}
			}
		}
	}
	sort.Strings(names)
	return names, notes, asks
}

// routes returns every name Caddy answers for (apps and outside addresses).
func routes() []string {
	files, _ := filepath.Glob(filepath.Join(opsAppConf()["APPS_DIR"], "_proxy", "conf", "sites", "*.caddy"))
	var out []string
	for _, f := range files {
		out = append(out, strings.TrimSuffix(filepath.Base(f), ".caddy"))
	}
	sort.Strings(out)
	return out
}

// backupFiles returns an app's backups, newest first.
func backupFiles(app string) []string {
	dir := opsAppConf()["APPS_BACKUP_DIR"]
	if dir == "" {
		dir = "/srv/backups"
	}
	files, _ := filepath.Glob(filepath.Join(dir, app, "*.tar.gz"))
	sort.Slice(files, func(i, j int) bool {
		a, _ := os.Stat(files[i])
		b, _ := os.Stat(files[j])
		return a != nil && b != nil && a.ModTime().After(b.ModTime())
	})
	return files
}

func opsAppStep(label string, args ...string) step {
	return step{Label: label, Args: append([]string{opsAppBin}, args...), Env: os.Environ()}
}

func opsAppOutput(args ...string) string {
	out, err := exec.Command(opsAppBin, args...).CombinedOutput()
	text := strings.TrimRight(string(out), "\n")
	if err != nil && text == "" {
		text = err.Error()
	}
	return text
}

// --- Menu ------------------------------------------------------------------------------

// Menu items with an empty key are group headings.
type appsPage struct {
	items  []menuItem
	cursor int
	w, h   int
}

func newAppsPage() *appsPage {
	p := &appsPage{items: []menuItem{
		{"", "Your apps", ""},
		{"list", "Your apps", "Every app, its address and whether it runs"},
		{"add", "Add an app", "Ready-made (Nextcloud, Jellyfin, Immich...) or any Docker image"},
		{"deploy", "Deploy an app from Git", "Your own website or SaaS (Kontor...): clone, .env, build, check"},
		{"outdated", "What can be updated", "New code or newer images, for every app. Only looks, changes nothing"},
		{"update", "Update an app", "Back up, pull the new code, rebuild, check the new version answers"},
		{"rollback", "Roll back an app", "Go back to the version before the last update"},
		{"auto", "Automatic updates", "Update an app by itself when you push; a version that doesn't answer goes back"},
		{"upgrade", "Upgrade Nextcloud", "To its newest major version, one at a time, with a backup before each"},
		{"control", "Start, stop, restart", "Or pull a newer image (apps made from an image)"},
		{"logs", "Logs", "Follow an app's logs (ctrl+c stops)"},
		{"env", "An app's settings", "What's in its .env (secrets hidden), and what's still empty"},
		{"remove", "Remove an app", "Backs it up first, then deletes its containers, data, name and folder"},
		{"", "Names", ""},
		{"route", "Name something outside Docker", "e.g. proxmox → https://192.168.1.10:8006, or a NAS"},
		{"unroute", "Remove a name", "The app (if any) keeps running"},
		{"", "Backups", ""},
		{"backup", "Back up now", "Data volumes + .env, into the backups folder (nightly backups run on their own)"},
		{"restore", "Backups and restore", "See what's backed up, and put one back"},
		{"", "Check", ""},
		{"doctor", "Check everything", "Caddy, DNS names, and whether each app answers"},
		{"ca", "Trust the certificates", "How to install Caddy's root certificate on your devices"},
	}}
	p.cursor = 1
	return p
}

func (p *appsPage) Init() tea.Cmd    { return nil }
func (p *appsPage) SetSize(w, h int) { p.w, p.h = w, h }
func (p *appsPage) Help() string     { return help("↑/↓", "move", "enter", "open", "esc", "back") }

// move goes to the next item in direction d, skipping headings.
func (p *appsPage) move(d int) {
	for i := p.cursor + d; i >= 0 && i < len(p.items); i += d {
		if p.items[i].key != "" {
			p.cursor = i
			return
		}
	}
}

func (p *appsPage) Update(msg tea.Msg) (page, tea.Cmd) {
	k, ok := msg.(tea.KeyMsg)
	if !ok {
		return p, nil
	}
	switch k.String() {
	case "up", "k", "shift+tab":
		p.move(-1)
	case "down", "j", "tab":
		p.move(1)
	case "esc", "q":
		return p, pop(nil)
	case "enter":
		return p, p.open(p.items[p.cursor].key)
	}
	return p, nil
}

// withApp asks which app (from apps), then calls then; with none, says why.
func withApp(title, question string, apps []string, none string, then func(string) tea.Cmd) tea.Cmd {
	if len(apps) == 0 {
		return push(newMessage(title, none))
	}
	return push(newPickApp(question, apps, false, then))
}

func run1(title string, args ...string) tea.Cmd {
	return push(newRun(title, []step{opsAppStep("", args...)}, nil))
}

func (p *appsPage) open(key string) tea.Cmd {
	noApps := "No apps yet. Add one with Add an app or Deploy an app from Git."
	switch key {
	case "list":
		return push(newMessage("Your apps", opsAppOutput("list")))
	case "add":
		return push(newAddApp())
	case "deploy":
		return push(newDeployForm())
	case "outdated":
		return run1("What can be updated", "outdated")
	case "update":
		return withApp("Update an app", "Update which app?", gitApps(),
			"No apps deployed from Git yet. Use Deploy an app from Git first.\n(Apps from an image: Start, stop, restart → Pull a newer image)",
			func(app string) tea.Cmd { return run1("Update "+app, "update", app) })
	case "rollback":
		return withApp("Roll back an app", "Roll back which app?", gitApps(),
			"Only apps deployed from Git can be rolled back, and there are none yet.",
			func(app string) tea.Cmd { return run1("Roll back "+app, "rollback", app) })
	case "auto":
		return withApp("Automatic updates", "Automatic updates for which app?", gitApps(),
			"Only apps deployed from Git can update by themselves, and there are none yet.",
			func(app string) tea.Cmd {
				state := "off"
				if autoOn(app) {
					state = "on"
				}
				return push(newChoice("Automatic updates for "+app+" are "+state+". When you push new code, it backs up, updates and checks the app answers.", []huh.Option[string]{
					huh.NewOption("On: update by itself", "on"), huh.NewOption("Off: only when I say so", "off"),
				}, func(v string) tea.Cmd { return run1("Automatic updates: "+app, "auto", app, v) }))
			})
	case "upgrade":
		return withApp("Upgrade Nextcloud", "Upgrade which app?", nextcloudApps(),
			"No Nextcloud apps. (Other apps from an image: Start, stop, restart → Pull a newer image)",
			func(app string) tea.Cmd {
				return push(newChoice("Upgrade "+app+" to the newest Nextcloud? It backs up before each step (the app stops for a moment).", []huh.Option[string]{
					huh.NewOption("Upgrade", "go"), huh.NewOption("Not now", ""),
				}, func(v string) tea.Cmd {
					if v == "" {
						return nil
					}
					return run1("Upgrade "+app, "upgrade", app, "--yes")
				}))
			})
	case "control":
		return withApp("Start, stop, restart", "Which app?", listApps(), noApps, func(app string) tea.Cmd {
			return push(newChoice("What should "+app+" do?", []huh.Option[string]{
				huh.NewOption("Restart", "restart"), huh.NewOption("Start (up)", "up"),
				huh.NewOption("Stop (down; data is kept)", "down"), huh.NewOption("Pull a newer image and start it", "pull"),
				huh.NewOption("Show its containers", "ps"),
			}, func(a string) tea.Cmd { return run1(a+" "+app, a, app) }))
		})
	case "logs":
		return withApp("Logs", "Logs of which app?", listApps(), noApps,
			func(app string) tea.Cmd { return run1("Logs: "+app+"  (ctrl+c stops)", "logs", app) })
	case "env":
		return withApp("Settings", "Show the settings of which app?", listApps(), noApps,
			func(app string) tea.Cmd { return push(newMessage("Settings: "+app, opsAppOutput("env", app))) })
	case "remove":
		return withApp("Remove an app", "Remove which app?", listApps(), noApps, func(app string) tea.Cmd {
			return push(newRemoveApp(app))
		})
	case "route":
		return push(newRouteForm())
	case "unroute":
		return withApp("Remove a name", "Remove which name?", routes(), "No names yet.",
			func(name string) tea.Cmd { return run1("Remove the name "+name, "unroute", name) })
	case "backup":
		return withApp("Back up now", "Back up which app?", listApps(), noApps, func(app string) tea.Cmd {
			if app == "*" {
				return run1("Back up everything", "backup", "--all")
			}
			return run1("Back up "+app, "backup", app)
		})
	case "restore":
		return push(newRestore())
	case "doctor":
		return run1("Check everything", "doctor")
	case "ca":
		return push(newMessage("Trust the certificates", opsAppOutput("ca")))
	}
	return nil
}

func (p *appsPage) View() string {
	var b strings.Builder
	b.WriteString("\n  " + sTitle.Render("Apps on this machine") + "  " +
		sMuted.Render(fmt.Sprintf("%d app(s), each at https://<name>.%s", len(listApps()), opsAppConf()["APPS_DOMAIN"])) + "\n")
	tw := 0
	for _, it := range p.items {
		tw = max(tw, len(it.title))
	}
	for i, it := range p.items {
		if it.key == "" {
			b.WriteString("\n  " + sMuted.Bold(true).Render(strings.ToUpper(it.title)) + "\n")
			continue
		}
		bar, title := "  ", sTitle.Render(fmt.Sprintf("%-*s", tw, it.title))
		if i == p.cursor {
			bar, title = " "+sSelBar.String(), sAcc.Bold(true).Render(fmt.Sprintf("%-*s", tw, it.title))
		}
		b.WriteString(bar + " " + title + "  " + sMuted.Render(it.desc) + "\n")
	}
	return b.String()
}

// --- Choose from a list -------------------------------------------------------------------

func newPickApp(title string, apps []string, withAll bool, then func(string) tea.Cmd) page {
	var opts []huh.Option[string]
	if withAll {
		opts = append(opts, huh.NewOption("All apps (+ Caddy's certificates)", "*"))
	}
	for _, a := range apps {
		opts = append(opts, huh.NewOption(a, a))
	}
	return newChoice(title, opts, then)
}

// newChoice asks one question from a list, then calls then with the answer.
func newChoice(title string, opts []huh.Option[string], then func(string) tea.Cmd) page {
	var v string
	f := huh.NewForm(huh.NewGroup(huh.NewSelect[string]().Title(title).Options(opts...).Value(&v)))
	return newFormPage(f, 90, help("enter", "choose", "esc", "back"), func() tea.Cmd { return then(v) })
}

// --- A form as a page ---------------------------------------------------------------------

type formDone struct{}

// formPage shows a huh form; when it's submitted, it closes and runs done().
type formPage struct {
	form  *huh.Form
	width int
	help  string
	done  func() tea.Cmd
}

func newFormPage(f *huh.Form, width int, helpText string, done func() tea.Cmd) *formPage {
	f = f.WithTheme(huh.ThemeCharm()).WithShowHelp(true)
	f.SubmitCmd = func() tea.Msg { return formDone{} }
	f.CancelCmd = func() tea.Msg { return setupCanceledMsg{} }
	return &formPage{form: f, width: width, help: helpText, done: done}
}

func (p *formPage) Init() tea.Cmd { return p.form.Init() }
func (p *formPage) SetSize(w, h int) {
	p.form = p.form.WithWidth(max(min(w-4, p.width), 30)).WithHeight(max(h-3, 10))
}
func (p *formPage) Help() string { return p.help }
func (p *formPage) View() string { return "\n" + lipglossIndent(p.form.View(), 2) }
func (p *formPage) Update(msg tea.Msg) (page, tea.Cmd) {
	switch m := msg.(type) {
	case formDone:
		return p, tea.Sequence(pop(nil), p.done())
	case setupCanceledMsg:
		return p, pop(nil)
	case tea.KeyMsg:
		if m.String() == "esc" {
			return p, pop(nil)
		}
	}
	f, cmd := p.form.Update(msg)
	if ff, ok := f.(*huh.Form); ok {
		p.form = ff
	}
	return p, cmd
}

var reAppName = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$`)

func validAppName(v string) error {
	if !reAppName.MatchString(v) {
		return fmt.Errorf("lowercase letters, digits and '-', e.g. kontor")
	}
	return nil
}

// validPortOrEmpty: empty means "the default".
func validPortOrEmpty(v string) error {
	if v == "" {
		return nil
	}
	return validPort(v)
}

// --- Add an app (template or image) ------------------------------------------------------

func newAddApp() page {
	names, notes, asks := templates()
	opts := []huh.Option[string]{huh.NewOption("Any Docker image (you give the image and its port)", "")}
	for _, n := range names {
		opts = append(opts, huh.NewOption(n, n))
	}
	return newChoice("Add which app?", opts, func(tpl string) tea.Cmd { return push(newAddForm(tpl, notes[tpl], asks[tpl])) })
}

func newAddForm(tpl, note, ask string) page {
	domain := opsAppConf()["APPS_DOMAIN"]
	name, image, port, go_ := tpl, "", "", true
	var answer, again string
	about := "A ready-made app (template " + tpl + ")."
	if note != "" {
		about += "\nAfterwards: " + strings.ReplaceAll(note, "_", `\_`) // _ would turn into italics
	}
	fields := []huh.Field{}
	if tpl == "" {
		about = "Any image from Docker Hub or another registry, e.g. louislam/uptime-kuma:1 on port 3001.\nIt keeps no data yet: if the app saves anything, uncomment volumes: in its compose.yml\n(in the apps folder) before you rely on it, then: Start, stop, restart → Start."
		name = ""
	}
	fields = append(fields,
		huh.NewNote().Title("Add an app").Description(about),
		huh.NewInput().Title("Name").Description("Its address becomes https://<name>."+domain).Value(&name).Validate(validAppName))
	if tpl == "" {
		fields = append(fields,
			huh.NewInput().Title("Image").Description("e.g. louislam/uptime-kuma:1").Value(&image).Validate(func(v string) error {
				if strings.TrimSpace(v) == "" || strings.ContainsAny(v, " \t") {
					return fmt.Errorf("an image name, e.g. louislam/uptime-kuma:1")
				}
				return nil
			}),
			huh.NewInput().Title("Port").Description("The port the app listens on inside its container (empty = 80)").Value(&port).Validate(validPortOrEmpty))
	}
	// The template's question; ops-app gets the answer through OPS_APP_ANSWER, not
	// its command line, so a password doesn't show in the process list.
	askKey, askQ, hasAsk := strings.Cut(ask, "|")
	secret := strings.Contains(askKey, "PASSWORD")
	if hasAsk {
		in := huh.NewInput().Title(askQ).Description("Saved as " + askKey + " in the app's .env").Value(&answer).
			Validate(func(v string) error {
				if strings.Contains(v, "'") {
					return fmt.Errorf("it can't contain ' (a single quote)")
				}
				return nil
			})
		if secret {
			in = in.EchoMode(huh.EchoModePassword)
		}
		fields = append(fields, in)
		if secret {
			fields = append(fields, huh.NewInput().Title("Again, to be sure").EchoMode(huh.EchoModePassword).Value(&again).
				Validate(func(v string) error {
					if v != answer {
						return fmt.Errorf("they don't match")
					}
					return nil
				}))
		}
	}
	fields = append(fields, huh.NewConfirm().Title("Add it now?").Affirmative("Add").Negative("Not now").Value(&go_))
	return newFormPage(huh.NewForm(huh.NewGroup(fields...)), 110, help("enter", "next", "shift+tab", "back", "esc", "leave"), func() tea.Cmd {
		if !go_ {
			return nil
		}
		args := []string{"new", strings.TrimSpace(name)}
		if tpl != "" {
			args = append(args, "--template", tpl)
		} else {
			args = append(args, "--image", strings.TrimSpace(image))
			if pt := strings.TrimSpace(port); pt != "" {
				args = append(args, "--port", pt)
			}
		}
		if hasAsk {
			st := opsAppStep("", args...)
			st.Env = append(st.Env, "OPS_APP_ANSWER="+answer)
			return push(newRun("Add "+name, []step{st}, nil))
		}
		return run1("Add "+name, args...)
	})
}

// --- Name something outside Docker --------------------------------------------------------

// Same rule as ops-app route.
var reAddress = regexp.MustCompile(`^(https?://)?[A-Za-z0-9._-]+(:[0-9]+)?$`)

func newRouteForm() page {
	domain := opsAppConf()["APPS_DOMAIN"]
	var name, addr string
	insecure, go_ := false, true
	f := huh.NewForm(huh.NewGroup(
		huh.NewNote().Title("Name something outside Docker").Description(
			"Gives a device or service on your network its own https://<name>."+domain+" through Caddy,\n"+
				"e.g. the Proxmox web UI, a NAS, or a router."),
		huh.NewInput().Title("Name").Description("e.g. proxmox → https://proxmox."+domain).Value(&name).Validate(validAppName),
		huh.NewInput().Title("Address").Description("Where it really is, e.g. https://192.168.1.10:8006 or 192.168.1.20:5000").
			Value(&addr).Validate(func(v string) error {
			if !reAddress.MatchString(strings.TrimSpace(v)) {
				return fmt.Errorf("e.g. https://192.168.1.10:8006")
			}
			return nil
		}),
		huh.NewConfirm().Title("Does it use a self-signed certificate?").
			Description("Yes for Proxmox and most devices' own HTTPS pages: Caddy then accepts it").Value(&insecure),
		huh.NewConfirm().Title("Add the name now?").Affirmative("Add").Negative("Not now").Value(&go_),
	))
	return newFormPage(f, 110, help("enter", "next", "shift+tab", "back", "esc", "leave"), func() tea.Cmd {
		if !go_ {
			return nil
		}
		args := []string{"route", strings.TrimSpace(name), strings.TrimSpace(addr)}
		if insecure {
			args = append(args, "--insecure")
		}
		return run1("Name "+name, args...)
	})
}

// --- Remove an app ------------------------------------------------------------------------

func newRemoveApp(app string) page {
	var typed string
	f := huh.NewForm(huh.NewGroup(
		huh.NewNote().Title("Remove "+app).Description(
			"This backs "+app+" up first, then stops it and deletes its containers, data volumes,\n"+
				"name and folder. Its files on the data disk (/srv/data) are kept. The backup lets you\n"+
				"restore it later from Backups and restore."),
		huh.NewInput().Title("Type the app's name to remove it").Value(&typed).Validate(func(v string) error {
			if strings.TrimSpace(v) != app {
				return fmt.Errorf("type %s exactly, or press esc to keep it", app)
			}
			return nil
		}),
	))
	return newFormPage(f, 100, help("enter", "remove", "esc", "keep it"), func() tea.Cmd {
		return run1("Remove "+app, "remove", app, "--yes")
	})
}

// --- Backups and restore ------------------------------------------------------------------

func newRestore() page {
	var apps []string
	for _, a := range listApps() {
		if len(backupFiles(a)) > 0 {
			apps = append(apps, a)
		}
	}
	// Removed apps have backups but no folder; list those too.
	dir := opsAppConf()["APPS_BACKUP_DIR"]
	if dir == "" {
		dir = "/srv/backups"
	}
	if entries, err := os.ReadDir(dir); err == nil {
		for _, e := range entries {
			if e.IsDir() && len(backupFiles(e.Name())) > 0 && !contains(apps, e.Name()) {
				apps = append(apps, e.Name())
			}
		}
	}
	sort.Strings(apps)
	if len(apps) == 0 {
		return newMessage("Backups and restore", "No backups yet. They're made nightly, or now with Back up now.")
	}
	return newChoice("Backups of which app?", optsOf(apps), func(app string) tea.Cmd {
		var opts []huh.Option[string]
		for _, f := range backupFiles(app) {
			label := filepath.Base(f)
			if st, err := os.Stat(f); err == nil {
				label = fmt.Sprintf("%s  %s  %s", st.ModTime().Format("2006-01-02 15:04"), humanSize(st.Size()), label)
			}
			opts = append(opts, huh.NewOption(label, f))
		}
		return push(newChoice("Put which backup of "+app+" back? (newest first)", opts, func(file string) tea.Cmd {
			return push(newConfirmPage("Restore "+app,
				"This replaces "+app+"'s current data with the backup\n  "+file+"\n\n"+
					"A backup of the current state is made first, so you can undo it the same way.",
				"Restore", func() tea.Cmd { return run1("Restore "+app, "restore", app, file, "--yes") }))
		}))
	})
}

func optsOf(xs []string) []huh.Option[string] {
	var opts []huh.Option[string]
	for _, x := range xs {
		opts = append(opts, huh.NewOption(x, x))
	}
	return opts
}

func contains(xs []string, x string) bool {
	for _, y := range xs {
		if y == x {
			return true
		}
	}
	return false
}

func humanSize(n int64) string {
	units := []string{"B", "KB", "MB", "GB", "TB"}
	f, i := float64(n), 0
	for f >= 1024 && i < len(units)-1 {
		f /= 1024
		i++
	}
	return fmt.Sprintf("%.1f %s", f, units[i])
}

// newConfirmPage explains something and asks yes/no; yes runs then.
func newConfirmPage(title, text, yes string, then func() tea.Cmd) page {
	ok := false
	f := huh.NewForm(huh.NewGroup(
		huh.NewNote().Title(title).Description(text),
		huh.NewConfirm().Title(yes+"?").Affirmative(yes).Negative("Cancel").Value(&ok),
	))
	return newFormPage(f, 100, help("←/→", "choose", "enter", "confirm", "esc", "cancel"), func() tea.Cmd {
		if !ok {
			return nil
		}
		return then()
	})
}

// --- Deploy form -----------------------------------------------------------------------

type deployDone struct{}

type deployForm struct {
	form                    *huh.Form
	name, url, branch, port string
	go_                     bool
	w, h                    int
}

var reGitURL = regexp.MustCompile(`^(https?://\S+|ssh://\S+|[A-Za-z0-9._-]+@[^:/\s]+:\S+|/\S+)$`)

func newDeployForm() *deployForm {
	p := &deployForm{go_: true}
	domain := opsAppConf()["APPS_DOMAIN"]
	p.form = huh.NewForm(
		huh.NewGroup(
			huh.NewNote().Title("Deploy an app from Git").Description(
				"For your own website or SaaS that has a Dockerfile and a compose file (like Kontor).\n"+
					"ops-app clones it, makes .env from its .env.example (fills in this app's address and\n"+
					"generates internal secrets), turns off the app's own front door if it has one, builds it,\n"+
					"puts it behind Caddy, and checks it answers. Re-running it is safe."),
			huh.NewInput().Title("Name").Description("Its address becomes https://<name>."+domain).Value(&p.name).
				Validate(func(v string) error {
					if !regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$`).MatchString(v) {
						return fmt.Errorf("lowercase letters, digits and '-', e.g. kontor")
					}
					return nil
				}),
			huh.NewInput().Title("Git URL").
				Description("Private repo? Use the SSH URL (git@github.com:you/app.git): a read-only deploy key is made, and you're shown where to add it").
				Value(&p.url).Validate(func(v string) error {
				if !reGitURL.MatchString(strings.TrimSpace(v)) {
					return fmt.Errorf("e.g. git@github.com:you/app.git or https://github.com/you/app.git")
				}
				return nil
			}),
			huh.NewInput().Title("Branch").Description("Empty = the repo's default branch").Value(&p.branch),
			huh.NewInput().Title("Port").Description("Empty = found automatically (compose file, Dockerfile EXPOSE)").Value(&p.port).
				Validate(func(v string) error {
					if v != "" && !reNum.MatchString(v) {
						return fmt.Errorf("a number, e.g. 8080")
					}
					return nil
				}),
			huh.NewConfirm().Title("Deploy it now?").Affirmative("Deploy").Negative("Not now").Value(&p.go_),
		),
	).WithTheme(huh.ThemeCharm()).WithShowHelp(true)
	p.form.SubmitCmd = func() tea.Msg { return deployDone{} }
	p.form.CancelCmd = func() tea.Msg { return setupCanceledMsg{} }
	return p
}

func (p *deployForm) Init() tea.Cmd { return p.form.Init() }
func (p *deployForm) SetSize(w, h int) {
	p.w, p.h = w, h
	p.form = p.form.WithWidth(max(min(w-4, 110), 40)).WithHeight(max(h-3, 10))
}
func (p *deployForm) Help() string { return help("enter", "next", "shift+tab", "back", "esc", "leave") }
func (p *deployForm) View() string { return "\n" + lipglossIndent(p.form.View(), 2) }
func (p *deployForm) Update(msg tea.Msg) (page, tea.Cmd) {
	switch m := msg.(type) {
	case deployDone:
		if !p.go_ {
			return p, pop(nil)
		}
		args := []string{"deploy", strings.TrimSpace(p.name), strings.TrimSpace(p.url)}
		if b := strings.TrimSpace(p.branch); b != "" {
			args = append(args, "--branch", b)
		}
		if pt := strings.TrimSpace(p.port); pt != "" {
			args = append(args, "--port", pt)
		}
		return p, tea.Sequence(pop(nil), push(newRun("Deploy "+p.name, []step{opsAppStep("", args...)}, nil)))
	case setupCanceledMsg:
		return p, pop(nil)
	case tea.KeyMsg:
		if m.String() == "esc" {
			return p, pop(nil)
		}
	}
	f, cmd := p.form.Update(msg)
	if ff, ok := f.(*huh.Form); ok {
		p.form = ff
	}
	return p, cmd
}

// --- Apps where app-proxy isn't installed --------------------------------------------------

// openApps opens the Apps page, or explains and offers to install app-proxy first.
func openApps(r *Repo) tea.Cmd {
	if hasOpsApp() {
		return push(newAppsPage())
	}
	if isProxmox() {
		return push(newMessage("Apps", "Apps (Caddy + ops-app) aren't installed on this Proxmox host, and they belong\n"+
			"in their own machine, not on the host itself.\n\n"+
			"Go back and use New machine → the apps recipe: it makes a VM with Docker, Caddy and\n"+
			"ops-app, and points every app name to it in AdGuard. Then, inside that VM:\n"+
			"  ssh <you>@<apps VM>   and   sudo ops-app   (or sudo /opt/ops-scripts/ops → Apps)"))
	}
	return push(newAppsInstall(r))
}

func newAppsInstall(r *Repo) page {
	domain := "home.internal"
	if cfg, err := r.LoadConfig(); err == nil && cfg["APPS_DOMAIN"] != "" {
		domain = cfg["APPS_DOMAIN"]
	}
	about := "Apps aren't set up on this machine yet. Setting them up installs:\n" +
		"  • Docker (if it isn't installed yet)\n" +
		"  • Caddy, the only container with ports (80/443): every app gets https://<name>.<domain>\n" +
		"  • the ops-app command, nightly app backups, and this Apps page\n\n" +
		"Caddy needs ports 80 and 443 free, so it can't run next to nginx (the nginx module).\n" +
		"Same as: sudo ./bootstrap.sh --only docker,app-proxy"
	if exec.Command("systemctl", "is-active", "--quiet", "nginx").Run() == nil {
		about += "\n\n" + sYel.Render("nginx is running here and holds ports 80/443: stop it first, or keep using nginx.")
	}
	go_ := true
	f := huh.NewForm(huh.NewGroup(
		huh.NewNote().Title("Set up apps on this machine").Description(about),
		huh.NewInput().Title("Domain for the apps").
			Description("home.internal for your own network (Caddy makes the certificates), or a domain you own").
			Value(&domain).Validate(func(v string) error {
			if !regexp.MustCompile(`^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$`).MatchString(v) {
				return fmt.Errorf("e.g. home.internal or apps.example.com")
			}
			return nil
		}),
		huh.NewConfirm().Title("Set it up now?").Affirmative("Set up").Negative("Not now").Value(&go_),
	))
	return newFormPage(f, 110, help("enter", "next", "shift+tab", "back", "esc", "leave"), func() tea.Cmd {
		if !go_ {
			return nil
		}
		// A config with the chosen domain on top of -c (if given), so the domain wins.
		tmp, err := os.CreateTemp("", "ops-apps-*.env")
		if err != nil {
			return push(newMessage("Set up apps", err.Error()))
		}
		if r.Config != "" {
			fmt.Fprintf(tmp, ". %s\n", shellQuote(r.Config))
		}
		fmt.Fprintf(tmp, "APPS_DOMAIN=%s\n", shellQuote(domain))
		tmp.Close()
		st := step{Args: []string{"bash", r.path("bootstrap.sh"), "-c", tmp.Name(), "--only", "docker,app-proxy"},
			Env: append(os.Environ(), "OPS_UI=1")}
		return push(newRun("Set up apps", []step{st}, func(ok bool) tea.Cmd {
			os.Remove(tmp.Name())
			if ok && hasOpsApp() {
				return push(newAppsPage()) // runs after leaving the run page
			}
			return nil
		}))
	})
}
