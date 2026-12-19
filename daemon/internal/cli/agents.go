package cli

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/spf13/cobra"

	"tex/internal/agenthook"
	"tex/internal/client"
	"tex/internal/proto"
)

// newInternal holds commands that other programs run, not people.
func newInternal() *cobra.Command {
	cmd := &cobra.Command{Use: "__internal", Hidden: true, Args: cobra.NoArgs}
	report := &cobra.Command{
		Use:   "agent-report <agent>",
		Short: "Tell the daemon how to resume the agent that runs this hook (reads the hook's JSON on stdin)",
		Args:  cobra.ExactArgs(1),
		// Hooks must never fail or print: Claude Code shows a SessionStart
		// hook's output to the model. Errors go to stderr, which the hook
		// command discards, and the exit status is 0.
		RunE: func(cmd *cobra.Command, args []string) error {
			if err := agentReport(args[0], cmd.InOrStdin()); err != nil {
				fmt.Fprintln(cmd.ErrOrStderr(), "tex:", err)
			}
			return nil
		},
	}
	cmd.AddCommand(report, newHandoffVersion())
	return cmd
}

func agentReport(agent string, stdin io.Reader) error {
	paneID := os.Getenv("TEX_PANE")
	if paneID == "" || os.Getenv("TEX_SOCKET") == "" {
		return nil // not in a tex pane
	}
	var in struct {
		SessionID string `json:"session_id"`
		Cwd       string `json:"cwd"`
	}
	if err := json.NewDecoder(io.LimitReader(stdin, 1<<20)).Decode(&in); err != nil {
		return fmt.Errorf("reading the hook input: %w", err)
	}
	if in.SessionID == "" {
		return fmt.Errorf("the hook input has no session_id")
	}
	if in.Cwd == "" {
		in.Cwd, _ = os.Getwd()
	}
	// Dial, never Connect: a hook must not start a daemon.
	c, err := client.Dial(proto.SocketPath(), "cli")
	if err != nil {
		return err
	}
	defer c.Close()
	return c.Call(&proto.Request{Type: "agent_report", PaneID: paneID, Agent: agent, AgentSessionID: in.SessionID, Cwd: in.Cwd}, nil)
}

func newIntegrations() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "integrations",
		Short: "Let coding agents come back in their panes after a restart",
		Long: "tex can start a coding agent again in its pane, in the same conversation, after the daemon\n" +
			"restarts (for example after a reboot). The agent tells tex its session id with a SessionStart hook.\n" +
			"Supported: claude (Claude Code, settings.json), codex (Codex, hooks.json) and opencode (a TUI plugin).",
		Args: cobra.NoArgs,
	}
	target := func(args []string) (string, error) {
		t, ok := agenthook.Targets[args[0]]
		if !ok {
			return "", fmt.Errorf("unknown agent %q (supported: %s)", args[0], strings.Join(agenthook.Names(), ", "))
		}
		return t.Path()
	}
	status := &cobra.Command{
		Use:   "status <agent>",
		Short: "Show whether the agent's hook is installed",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			path, err := target(args)
			if err != nil {
				return err
			}
			ok, err := agenthook.Installed(args[0], path)
			if err != nil {
				return err
			}
			state := "not installed"
			if ok {
				state = "installed"
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: %s (%s)\n", args[0], state, path)
			if !ok {
				return exitError(1)
			}
			return nil
		},
	}
	install := &cobra.Command{
		Use:   "install <agent>",
		Short: "Add the hook to the agent's settings",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			path, err := target(args)
			if err != nil {
				return err
			}
			changed, err := agenthook.Install(args[0], path)
			if err != nil {
				return err
			}
			if changed {
				fmt.Fprintf(cmd.OutOrStdout(), "%s: installed in %s. Sessions started from now on can be resumed.\n", args[0], path)
				if note := agenthook.Targets[args[0]].Note; note != "" {
					fmt.Fprintln(cmd.OutOrStdout(), note)
				}
			} else {
				fmt.Fprintf(cmd.OutOrStdout(), "%s: already installed in %s\n", args[0], path)
			}
			return nil
		},
	}
	uninstall := &cobra.Command{
		Use:   "uninstall <agent>",
		Short: "Remove the hook from the agent's settings",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			path, err := target(args)
			if err != nil {
				return err
			}
			changed, err := agenthook.Uninstall(args[0], path)
			if err != nil {
				return err
			}
			if changed {
				fmt.Fprintf(cmd.OutOrStdout(), "%s: removed from %s\n", args[0], path)
			} else {
				fmt.Fprintf(cmd.OutOrStdout(), "%s: not installed in %s\n", args[0], path)
			}
			return nil
		},
	}
	cmd.AddCommand(status, install, uninstall)
	return cmd
}
