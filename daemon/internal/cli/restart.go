package cli

import (
	"errors"
	"fmt"
	"strconv"
	"time"

	"github.com/spf13/cobra"

	"tex/internal/client"
	"tex/internal/proto"
	"tex/internal/server"
)

// newDaemonRestart is `tex daemon restart`: the daemon replaces its program
// with this tex binary and keeps every pane running (PROTOCOL.md
// "Restarting texd").
func newDaemonRestart() *cobra.Command {
	return &cobra.Command{
		Use:   "restart",
		Short: "Restart the daemon from this tex binary; every pane keeps running",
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
			bin, err := client.Binary()
			if err != nil {
				return err
			}
			if err := c.Call(&proto.Request{Type: "restart", Binary: bin}, nil); err != nil {
				return err
			}
			// The old program stops accepting, then closes every connection
			// and execs. The socket stays bound, so once this connection has
			// closed, the next hello is answered by the new program.
			select {
			case <-c.Done():
			case <-time.After(15 * time.Second):
				return errors.New("the daemon didn't restart within 15s; see the daemon log")
			}
			deadline := time.Now().Add(15 * time.Second)
			for time.Now().Before(deadline) {
				nc, err := client.Dial(socket, "cli")
				if err != nil {
					time.Sleep(100 * time.Millisecond)
					continue
				}
				h := nc.Hello
				nc.Close()
				fmt.Fprintf(cmd.OutOrStdout(), "tex daemon: restarted (pid %d, version %s)\n", h.PID, h.DaemonVersion)
				return nil
			}
			return errors.New("the daemon didn't come back within 15s; see the daemon log")
		},
	}
}

// newHandoffVersion prints the restart handoff format this binary reads. A
// daemon runs it before exec'ing the binary (server.checkRestart).
func newHandoffVersion() *cobra.Command {
	return &cobra.Command{
		Use:  "handoff-version",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			fmt.Fprintln(cmd.OutOrStdout(), strconv.Itoa(server.HandoffVersion))
			return nil
		},
	}
}
