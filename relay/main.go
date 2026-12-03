// LibrarianMP relay: a lightweight coordinator for the Librarian multiplayer mod.
//
// Hosts register lobbies, players browse the ones accepting players, and the relay introduces
// them and carries their traffic when they use the relay route. See coord.go for the protocol
// and legacy.go for the older room protocol the current bridge still speaks.
//
// Everything is configured through environment variables (see .env.example); only LMP_PASSWORD
// is required.
package main

import (
	"crypto/tls"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func envInt(k string, def int) int {
	if v := os.Getenv(k); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil {
			log.Fatalf("%s must be a number, got %q", k, v)
		}
		return n
	}
	return def
}

func envBool(k string, def bool) bool {
	switch strings.ToLower(os.Getenv(k)) {
	case "":
		return def
	case "1", "true", "yes", "on":
		return true
	case "0", "false", "no", "off":
		return false
	}
	log.Fatalf("%s must be true or false", k)
	return def
}

func main() {
	c := defaultConfig()
	c.Addr = env("LMP_ADDR", c.Addr)
	c.Pass = env("LMP_PASSWORD", "")
	c.Cert = env("LMP_TLS_CERT", "")
	c.Key = env("LMP_TLS_KEY", "")
	c.Name = env("LMP_RELAY_NAME", c.Name)
	c.MOTD = env("LMP_MOTD", "")
	c.MaxLobbies = envInt("LMP_MAX_LOBBIES", c.MaxLobbies)
	c.MaxPlayers = envInt("LMP_MAX_PLAYERS", c.MaxPlayers)
	c.Forward = envBool("LMP_FORWARD_TRAFFIC", c.Forward)
	c.AuthLimit = envInt("LMP_AUTH_LIMIT", c.AuthLimit)
	c.HealthAddr = env("LMP_HEALTH_ADDR", c.HealthAddr)
	c.StatusPage = envBool("LMP_STATUS_PAGE", false)
	c.LogLevel = env("LMP_LOG_LEVEL", c.LogLevel)
	c.MaxMsg = envInt("LMP_MAX_MESSAGE_BYTES", c.MaxMsg)
	c.SendBuffer = envInt("LMP_SEND_BUFFER", c.SendBuffer)

	addr := flag.String("addr", "", "game listen address (default LMP_ADDR or :7777)")
	pass := flag.String("pass", "", "relay password (default LMP_PASSWORD)")
	ver := flag.Bool("version", false, "print version")
	hc := flag.Bool("healthcheck", false, "check /healthz on LMP_HEALTH_ADDR and exit (for Docker)")
	flag.Parse()
	if *addr != "" {
		c.Addr = *addr
	}
	if *pass != "" {
		c.Pass = *pass
	}
	if *ver {
		fmt.Println(Version)
		return
	}
	if *hc {
		if err := healthcheck(c.HealthAddr); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if c.Pass == "" {
		log.Fatal("LMP_PASSWORD is required: set it in .env (a long random password)")
	}
	if c.MaxPlayers < 2 {
		c.MaxPlayers = 2
	}

	var ln net.Listener
	var err error
	if c.Cert != "" {
		pair, e := tls.LoadX509KeyPair(c.Cert, c.Key)
		if e != nil {
			log.Fatal(e)
		}
		ln, err = tls.Listen("tcp", c.Addr, &tls.Config{Certificates: []tls.Certificate{pair}})
	} else {
		ln, err = net.Listen("tcp", c.Addr)
	}
	if err != nil {
		log.Fatal(err)
	}
	s := newServer(c)
	if c.HealthAddr != "" && c.HealthAddr != "off" {
		go func() {
			srv := &http.Server{Addr: c.HealthAddr, Handler: s.healthHandler(), ReadHeaderTimeout: 5 * time.Second}
			log.Fatal(srv.ListenAndServe())
		}()
	}
	log.Printf("LibrarianMP relay %s (protocol %d) listening on %s (tls=%v, forward=%v, health %s)",
		Version, RelayProto, c.Addr, c.Cert != "", c.Forward, c.HealthAddr)
	s.serve(ln)
}
