// wsclient <socket> <exec|attach> <container> <stdin true|false> <seconds> [cmd...]
// Streams over v4.channel.k8s.io and writes the command's stdout to ours.
package main

import (
	"context"
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"

	"golang.org/x/net/websocket"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	cri "k8s.io/cri-api/pkg/apis/runtime/v1"
)

func check(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "wsclient:", err)
		os.Exit(1)
	}
}

func main() {
	a := os.Args
	conn, err := grpc.NewClient("unix://"+a[1], grpc.WithTransportCredentials(insecure.NewCredentials()))
	check(err)
	rt := cri.NewRuntimeServiceClient(conn)
	stdin := a[4] == "true"
	secs, _ := strconv.Atoi(a[5])
	var u string
	if a[2] == "exec" {
		r, err := rt.Exec(context.Background(), &cri.ExecRequest{ContainerId: a[3], Cmd: a[6:], Stdin: stdin, Stdout: true})
		check(err)
		u = r.Url
	} else {
		r, err := rt.Attach(context.Background(), &cri.AttachRequest{ContainerId: a[3], Stdin: stdin, Stdout: true})
		check(err)
		u = r.Url
	}
	cfg, err := websocket.NewConfig("ws"+strings.TrimPrefix(u, "http"), "http://localhost")
	check(err)
	cfg.Protocol = []string{"v4.channel.k8s.io"}
	ws, err := websocket.DialConfig(cfg)
	check(err)
	if stdin {
		check(websocket.Message.Send(ws, []byte("\x00hi\n")))
	}
	start := time.Now()
	ws.SetDeadline(start.Add(time.Duration(secs) * time.Second))
	for {
		var f []byte
		if err := websocket.Message.Receive(ws, &f); err != nil {
			fmt.Fprintf(os.Stderr, "ended after %.1fs: %v", time.Since(start).Seconds(), err)
			return
		}
		if len(f) > 1 && f[0] == 1 {
			os.Stdout.Write(f[1:])
		} else if len(f) > 1 && f[0] == 3 {
			fmt.Fprintf(os.Stderr, "status after %.1fs: %s ", time.Since(start).Seconds(), f[1:])
		}
	}
}
