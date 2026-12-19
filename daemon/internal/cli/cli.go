// Package cli implements the `tex` command line.
package cli

import (
	"errors"
	"fmt"
	"os"
	"strings"
	"text/tabwriter"
	"time"

	"github.com/spf13/cobra"
	"golang.org/x/term"

	"tex/internal/client"
	"tex/internal/proto"
)

// Execute runs the CLI and returns the process exit code.
func Execute() int {
	root := newRoot()
	if err := root.Execute(); err != nil {
		var ee exitError
		if errors.As(err, &ee) {
			return int(ee)
		}
		fmt.Fprintln(os.Stderr, "tex:", err)
		return 1
	}
	return 0
}

type exitError int

func (e exitError) Error() string { return fmt.Sprintf("exit %d", int(e)) }

func newRoot() *cobra.Command {
	root := &cobra.Command{
		Use:           "tex",
		Short:         "tex: a terminal multiplexer whose shells outlive the app",
		SilenceUsage:  true,
		SilenceErrors: true,
	}
	root.AddCommand(newLs(), newNew(), newAttach(), newKill(), newDaemon(), newVersion(), newIntegrations(), newInternal())
	return root
}

func connect() (*client.Client, error) {
	return client.Connect(proto.SocketPath(), "cli")
}

func newVersion() *cobra.Command {
	return &cobra.Command{
		Use:   "version",
		Short: "Print the tex version",
		Run: func(cmd *cobra.Command, _ []string) {
			fmt.Fprintf(cmd.OutOrStdout(), "tex %s (protocol v%d)\n", proto.DaemonVersion, proto.Version)
		},
	}
}

// ---- ls ----

func newLs() *cobra.Command {
	var panes bool
	cmd := &cobra.Command{
		Use:     "ls",
		Aliases: []string{"list"},
		Short:   "List sessions",
		Args:    cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			c, err := connect()
			if err != nil {
				return err
			}
			defer c.Close()
			sessions, err := c.List()
			if err != nil {
				return err
			}
			w := tabwriter.NewWriter(cmd.OutOrStdout(), 0, 4, 2, ' ', 0)
			fmt.Fprintln(w, "SESSION\tID\tPANES\tCLIENTS\tCREATED")
			for _, s := range sessions {
				fmt.Fprintf(w, "%s\t%s\t%d\t%d\t%s\n", s.Name, s.ID, len(s.Panes), s.Clients, ago(s.CreatedAt))
				if panes {
					for _, p := range s.Panes {
						st := p.Status
						if p.ExitCode != nil {
							st = fmt.Sprintf("exited(%d)", *p.ExitCode)
						}
						fmt.Fprintf(w, "  └ %s\t%s\t%dx%d\t%s\t%s\n", p.ID, st, p.Cols, p.Rows, p.Title, ago(p.LastActivity))
					}
				}
			}
			return w.Flush()
		},
	}
	cmd.Flags().BoolVarP(&panes, "panes", "p", false, "also list panes")
	return cmd
}

func ago(t time.Time) string {
	d := time.Since(t)
	switch {
	case d < time.Minute:
		return fmt.Sprintf("%ds ago", int(d.Seconds()))
	case d < time.Hour:
		return fmt.Sprintf("%dm ago", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%dh ago", int(d.Hours()))
	default:
		return t.Local().Format("2006-01-02 15:04")
	}
}

// ---- new ----

func newNew() *cobra.Command {
	var name, cwd string
	var detached bool
	cmd := &cobra.Command{
		Use:   "new [-s name] [-c cwd] [-d] [-- command args...]",
		Short: "Create a session (and attach to it when run in a terminal)",
		RunE: func(cmd *cobra.Command, args []string) error {
			if cwd == "" {
				cwd, _ = os.Getwd()
			}
			c, err := connect()
			if err != nil {
				return err
			}
			defer c.Close()
			req := &proto.Request{Type: "new_session", Name: name, Cwd: cwd, Command: args}
			attach := !detached && term.IsTerminal(int(os.Stdin.Fd())) && term.IsTerminal(int(os.Stdout.Fd()))
			if attach {
				if w, h, err := term.GetSize(int(os.Stdout.Fd())); err == nil && w > 0 && h > 0 {
					req.Cols, req.Rows = w, h
				}
			}
			var out proto.SessionCreated
			if err := c.Call(req, &out); err != nil {
				return err
			}
			if len(out.Session.Panes) == 0 {
				return errors.New("daemon returned a session without panes")
			}
			paneID := out.Session.Panes[0].ID
			if !attach {
				fmt.Fprintf(cmd.OutOrStdout(), "%s\t%s\t%s\n", out.Session.Name, out.Session.ID, paneID)
				return nil
			}
			return runAttach(c, paneID)
		},
	}
	cmd.Flags().StringVarP(&name, "session", "s", "", "session name (default: random, e.g. polished-savanna)")
	cmd.Flags().StringVarP(&cwd, "cwd", "c", "", "working directory (default: current directory)")
	cmd.Flags().BoolVarP(&detached, "detached", "d", false, "don't attach")
	return cmd
}

// ---- attach ----

func newAttach() *cobra.Command {
	return &cobra.Command{
		Use:     "attach [session-name|session-id|pane-id]",
		Aliases: []string{"a"},
		Short:   "Attach this terminal to a pane (detach with Ctrl-b d)",
		Args:    cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := connect()
			if err != nil {
				return err
			}
			defer c.Close()
			target := ""
			if len(args) == 1 {
				target = args[0]
			}
			sessions, err := c.List()
			if err != nil {
				return err
			}
			paneID, err := resolvePane(sessions, target)
			if err != nil {
				return err
			}
			return runAttach(c, paneID)
		},
	}
}

func runAttach(c *client.Client, paneID string) error {
	res, err := client.Attach(c, paneID, os.Stdin, os.Stdout)
	if err != nil {
		return err
	}
	fmt.Fprintln(os.Stderr, res.String())
	if res.Lost {
		return exitError(1)
	}
	return nil
}

// resolvePane maps a pane id, session id, or session name to a pane id. An
// empty target means the most recently created session.
func resolvePane(sessions []proto.Session, target string) (string, error) {
	if len(sessions) == 0 {
		return "", errors.New("no sessions (create one with `tex new`)")
	}
	pick := func(s proto.Session) (string, error) {
		for _, p := range s.Panes {
			if p.Status == proto.StatusRunning {
				return p.ID, nil
			}
		}
		if len(s.Panes) > 0 {
			return s.Panes[0].ID, nil
		}
		return "", fmt.Errorf("session %s has no panes", s.Name)
	}
	if target == "" {
		return pick(sessions[len(sessions)-1])
	}
	for _, s := range sessions {
		for _, p := range s.Panes {
			if p.ID == target {
				return p.ID, nil
			}
		}
	}
	for _, s := range sessions {
		if s.ID == target || s.Name == target {
			return pick(s)
		}
	}
	return "", fmt.Errorf("no session or pane %q", target)
}

// ---- kill ----

func newKill() *cobra.Command {
	return &cobra.Command{
		Use:   "kill <session-name|session-id|pane-id>",
		Short: "Kill a session or a single pane",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			c, err := connect()
			if err != nil {
				return err
			}
			defer c.Close()
			sessions, err := c.List()
			if err != nil {
				return err
			}
			target := args[0]
			for _, s := range sessions {
				for _, p := range s.Panes {
					if p.ID == target {
						return c.Call(&proto.Request{Type: "kill_pane", PaneID: p.ID}, nil)
					}
				}
			}
			for _, s := range sessions {
				if s.ID == target || s.Name == target {
					return c.Call(&proto.Request{Type: "kill_session", SessionID: s.ID}, nil)
				}
			}
			return fmt.Errorf("no session or pane %q", target)
		},
	}
}

// ---- daemon ----

func newDaemon() *cobra.Command {
	var foreground bool
	cmd := &cobra.Command{
		Use:   "daemon",
		Short: "Start the tex daemon (detached unless --foreground)",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			socket := proto.SocketPath()
			if foreground {
				return runForeground(socket)
			}
			return daemonize(socket)
		},
	}
	cmd.Flags().BoolVar(&foreground, "foreground", false, "run in the foreground (used by the self-daemonising re-exec)")

	status := &cobra.Command{
		Use:   "status",
		Short: "Show daemon status",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			socket := proto.SocketPath()
			c, err := client.Dial(socket, "cli")
			if err != nil {
				if client.IsNotRunning(err) {
					fmt.Fprintf(cmd.OutOrStdout(), "tex daemon: not running (socket %s)\n", socket)
					return exitError(1)
				}
				return err
			}
			defer c.Close()
			var st proto.Status
			if err := c.Call(&proto.Request{Type: "status"}, &st); err != nil {
				return err
			}
			w := tabwriter.NewWriter(cmd.OutOrStdout(), 0, 4, 2, ' ', 0)
			fmt.Fprintf(w, "status:\trunning\n")
			fmt.Fprintf(w, "pid:\t%d\n", st.PID)
			fmt.Fprintf(w, "version:\t%s\n", st.Version)
			fmt.Fprintf(w, "engine:\t%s\n", st.Engine)
			fmt.Fprintf(w, "started:\t%s (%s)\n", st.StartedAt.Local().Format(time.RFC3339), strings.TrimSuffix(ago(st.StartedAt), " ago"))
			fmt.Fprintf(w, "socket:\t%s\n", st.Socket)
			fmt.Fprintf(w, "sessions:\t%d\n", st.Sessions)
			fmt.Fprintf(w, "panes:\t%d running, %d exited\n", st.PanesRunning, st.PanesExited)
			return w.Flush()
		},
	}
	var discard bool
	stop := &cobra.Command{
		Use:   "stop",
		Short: "Stop the daemon (SIGHUPs every pane; sessions come back at the next start unless --discard)",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			socket := proto.SocketPath()
			c, err := client.Dial(socket, "cli")
			if err != nil {
				if client.IsNotRunning(err) {
					fmt.Fprintln(cmd.OutOrStdout(), "tex daemon: not running")
					return nil
				}
				return err
			}
			defer c.Close()
			if err := c.Call(&proto.Request{Type: "shutdown", Discard: discard}, nil); err != nil {
				return err
			}
			// Wait for the socket to go away.
			deadline := time.Now().Add(5 * time.Second)
			for time.Now().Before(deadline) {
				if _, err := client.Dial(socket, "cli"); err != nil {
					break
				}
				time.Sleep(50 * time.Millisecond)
			}
			fmt.Fprintln(cmd.OutOrStdout(), "tex daemon: stopped")
			return nil
		},
	}
	stop.Flags().BoolVar(&discard, "discard", false, "delete the saved sessions instead of restoring them at the next start")
	cmd.AddCommand(status, stop, newDaemonRestart())
	return cmd
}
