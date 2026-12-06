package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"reflect"
	"sync"
	"syscall"
	"time"

	"github.com/thanostourik/foblet/internal/address"
	"github.com/thanostourik/foblet/internal/api"
	"github.com/thanostourik/foblet/internal/config"
	"github.com/thanostourik/foblet/internal/entry"
	"github.com/thanostourik/foblet/internal/module"
	"github.com/thanostourik/foblet/internal/passbolt"
	"github.com/thanostourik/foblet/internal/peer"
	"github.com/thanostourik/foblet/internal/signer"
	"github.com/thanostourik/foblet/internal/store"
)

type Status struct {
	User       string
	Store      int
	StoreError string
	Passbolt   *passbolt.Status
	Keys       []signer.KeyStatus
	Modules    []ModuleStatus
	Addresses  []address.Status
}

type ModuleStatus struct {
	Name       string
	Hosts      []string
	Login      string
	Type       string
	EntryFrom  string
	EntryError string
}

type Listed struct {
	From string
	Name string
	URIs []string
}

type service struct {
	store *store.Store
	api   *api.Server

	reloading sync.Mutex
	mu        sync.RWMutex
	running   *running
}

type running struct {
	config     *config.Config
	modules    []module.Module
	connection *passbolt.Connection
	source     *passbolt.Source
	stopSource context.CancelFunc
	signer     *signer.Signer
	addresses  map[string]*address.Address
}

func Run() error {
	log.SetFlags(0)
	opened, err := store.Open(config.StoreDir)
	if err != nil {
		return err
	}
	s := &service{store: opened}
	s.api = api.New(map[string]api.NewLogin{"basic": api.Basic, "bearer": api.Bearer}, s.lookup)
	sshListener, err := listen(config.SSHSocket)
	if err != nil {
		return err
	}
	controlListener, err := listen(config.ControlSocket)
	if err != nil {
		return err
	}
	apiListener, err := listen(config.APISocket)
	if err != nil {
		return err
	}
	if err := s.reload(); err != nil {
		return err
	}
	go s.serveSigner(sshListener)
	go func() { log.Fatalf("control socket: %v", s.control().Serve(controlListener)) }()
	go func() { log.Fatalf("api socket: %v", s.api.HTTPServer().Serve(apiListener)) }()
	notifyReady()

	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)
	<-signals
	return nil
}

func listen(path string) (net.Listener, error) {
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	listener, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	// anyone may connect: who is served is decided from the caller's user, not from file permissions
	return listener, os.Chmod(path, 0o666)
}

func notifyReady() {
	path := os.Getenv("NOTIFY_SOCKET")
	if path == "" {
		return
	}
	conn, err := net.Dial("unixgram", path)
	if err != nil {
		return
	}
	defer conn.Close()
	conn.Write([]byte("READY=1"))
}

func (s *service) reload() error {
	s.reloading.Lock()
	defer s.reloading.Unlock()
	cfg, err := config.Load()
	if err != nil {
		return err
	}
	modules, err := module.Load(config.ModulesDir)
	if err != nil {
		return err
	}
	saved, err := s.store.Source()
	if err != nil {
		return err
	}
	next := &running{config: cfg, modules: modules, addresses: map[string]*address.Address{}}
	if saved != nil {
		next.connection = &passbolt.Connection{URL: saved.URL, Key: saved.Key, Passphrase: saved.Passphrase}
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	previous := s.running
	if previous == nil {
		previous = &running{config: &config.Config{}}
	}

	if previous.source != nil && reflect.DeepEqual(previous.connection, next.connection) {
		next.source, next.stopSource = previous.source, previous.stopSource
	} else {
		if previous.source != nil {
			previous.stopSource()
		}
		if next.connection != nil {
			ctx, stop := context.WithCancel(context.Background())
			next.source, next.stopSource = passbolt.New(*next.connection), stop
			go next.source.Run(ctx)
		}
	}

	if previous.signer != nil && reflect.DeepEqual(previous.config.SSH.Keys, cfg.SSH.Keys) {
		next.signer = previous.signer
	} else {
		next.signer = signer.New(cfg.SSH.Keys, s.lookup)
	}

	for name, served := range previous.addresses {
		if wanted, ok := cfg.Addresses[name]; ok && served.Same(wanted, cfg.User, cfg.UID) {
			next.addresses[name] = served
			served.Start()
		} else {
			served.Stop()
		}
	}
	for _, name := range cfg.AddressNames() {
		if next.addresses[name] == nil {
			next.addresses[name] = address.New(name, cfg.Addresses[name], cfg.User, cfg.UID, s.lookup)
			next.addresses[name].Start()
		}
	}
	s.running = next
	s.api.Set(api.Settings{User: cfg.User, UID: cfg.UID, Modules: modules})
	return nil
}

func (s *service) lookup(ctx context.Context, key string) (entry.Entry, string, error) {
	found, ok, err := s.store.Get(key)
	if err != nil {
		return entry.Entry{}, "", err
	}
	if ok {
		return found, "store", nil
	}
	source := s.current().source
	if source == nil {
		return entry.Entry{}, "", fmt.Errorf("no entry for %q in the store, and Passbolt is not connected", key)
	}
	found, ok, err = source.Find(ctx, key)
	if err != nil {
		return entry.Entry{}, "", err
	}
	if !ok {
		return entry.Entry{}, "", fmt.Errorf("no entry for %q in the store or in Passbolt", key)
	}
	return found, "passbolt", nil
}

func (s *service) current() *running {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.running
}

func (s *service) serveSigner(listener net.Listener) {
	for {
		conn, err := listener.Accept()
		var passing interface{ Temporary() bool }
		if errors.As(err, &passing) && passing.Temporary() {
			log.Printf("signer: %v", err)
			time.Sleep(time.Second)
			continue
		}
		if err != nil {
			// systemd starts the service again, which a signer that stopped listening would never get
			log.Fatalf("signer: %v", err)
		}
		now := s.current()
		go now.signer.Serve(conn, now.config.UID)
	}
}

type callerKey struct{}

func (s *service) control() *http.Server {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /status", s.allow(false, func(r *http.Request) (any, error) {
		now := s.current()
		if now.source != nil {
			now.source.WaitFirstAttempt(r.Context(), 5*time.Second)
		}
		// a lookup with an ended context does not wait for Passbolt: status reports what is there now
		ctx, cancel := context.WithCancel(r.Context())
		cancel()
		status := Status{User: now.config.User, Keys: now.signer.Status(ctx)}
		keys, err := s.store.Keys()
		if err != nil {
			status.StoreError = err.Error()
		}
		status.Store = len(keys)
		if now.source != nil {
			sourceStatus := now.source.Status()
			status.Passbolt = &sourceStatus
		}
		for _, found := range now.modules {
			moduleStatus := ModuleStatus{Name: found.Name, Hosts: found.Front.Hosts, Login: found.Front.Login, Type: found.Front.Type}
			_, from, err := s.lookup(ctx, found.Front.Login)
			moduleStatus.EntryFrom = from
			if err != nil {
				moduleStatus.EntryError = err.Error()
			}
			status.Modules = append(status.Modules, moduleStatus)
		}
		for _, name := range now.config.AddressNames() {
			status.Addresses = append(status.Addresses, now.addresses[name].Status(ctx))
		}
		return status, nil
	}))
	mux.HandleFunc("GET /list", s.allow(false, func(r *http.Request) (any, error) {
		keys, err := s.store.Keys()
		if err != nil {
			return nil, err
		}
		listed := []Listed{}
		for _, key := range keys {
			listed = append(listed, Listed{From: "store", Name: key})
		}
		if source := s.current().source; source != nil {
			for _, item := range source.List() {
				listed = append(listed, Listed{From: "passbolt", Name: item.Name, URIs: item.URIs})
			}
		}
		return listed, nil
	}))
	mux.HandleFunc("POST /reload", s.allow(true, func(r *http.Request) (any, error) {
		if err := s.reload(); err != nil {
			return nil, err
		}
		if source := s.current().source; source != nil {
			ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
			defer cancel()
			if source.Attempted() {
				source.Refresh(ctx)
			} else {
				source.WaitFirstAttempt(ctx, 20*time.Second)
			}
		}
		return struct{}{}, nil
	}))
	return &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       30 * time.Second,
		ConnContext: func(ctx context.Context, conn net.Conn) context.Context {
			uid, err := peer.UnixUID(conn)
			if err != nil {
				uid = -1
			}
			return context.WithValue(ctx, callerKey{}, uid)
		},
	}
}

func (s *service) allow(rootOnly bool, answer func(*http.Request) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		uid, _ := r.Context().Value(callerKey{}).(int)
		user := s.current().config
		if uid != 0 && (rootOnly || uid != user.UID) {
			http.Error(w, fmt.Sprintf("only root and the user %q may ask foblet about its entries", user.User), http.StatusForbidden)
			return
		}
		value, err := answer(r)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(value)
	}
}
