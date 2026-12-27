package http

// Runs SyncYomi's real sync code with an empty throwaway database, so the app's sync can be tested
// without an account, a real server or a real library. Copied into SyncYomi's internal/http by ci-sync-server.sh.

import (
	"context"
	"net/http"
	"os"
	"strings"
	gosync "sync"
	"testing"
	"time"

	"github.com/SyncYomi/SyncYomi/internal/backup"
	"github.com/SyncYomi/SyncYomi/internal/database"
	"github.com/SyncYomi/SyncYomi/internal/domain"
	"github.com/SyncYomi/SyncYomi/internal/logger"
	"github.com/SyncYomi/SyncYomi/internal/sync"
	"github.com/go-chi/chi/v5"
	"github.com/rs/zerolog"
)

type fixtureNotifier struct{}

func (fixtureNotifier) Find(context.Context, domain.NotificationQueryParams) ([]domain.Notification, int, error) {
	return nil, 0, nil
}
func (fixtureNotifier) FindByID(context.Context, int) (*domain.Notification, error) { return nil, nil }
func (fixtureNotifier) Store(context.Context, domain.Notification) (*domain.Notification, error) {
	return nil, nil
}
func (fixtureNotifier) Update(context.Context, domain.Notification) (*domain.Notification, error) {
	return nil, nil
}
func (fixtureNotifier) Delete(context.Context, int) error                         { return nil }
func (fixtureNotifier) Send(domain.NotificationEvent, domain.NotificationPayload) {}
func (fixtureNotifier) Test(context.Context, domain.Notification) error           { return nil }
func (fixtureNotifier) Close()                                                    {}

func TestEggikuFixtureServer(t *testing.T) {
	address := os.Getenv("EGGIKU_FIXTURE")
	if address == "" {
		t.Skip("only runs for Eggiku's tests")
	}
	log := logger.Mock()
	db, err := database.NewDB(&domain.Config{DatabaseType: "sqlite", ConfigPath: t.TempDir()}, log)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Open(); err != nil {
		t.Fatal(err)
	}
	keys := database.NewAPIRepo(log, db)
	service := sync.NewService(log, database.NewSyncRepo(log, db, 3), database.NewSyncStore(log, db, 3), fixtureNotifier{}, keys, backup.NoLimit)

	var lock gosync.Mutex
	known := map[string]bool{}
	router := chi.NewRouter()
	router.Use(func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			token := r.Header.Get("X-API-Token")
			if !strings.HasPrefix(token, "fixture-") {
				http.Error(w, "Unauthorized", http.StatusUnauthorized)
				return
			}
			lock.Lock()
			if !known[token] {
				if err := keys.Store(r.Context(), &domain.APIKey{Name: token, Key: token, Scopes: []string{}}); err != nil {
					t.Error(err)
				}
				known[token] = true
			}
			lock.Unlock()
			next.ServeHTTP(w, r)
		})
	})
	router.Route("/api/sync", newSyncHandler(encoder{}, zerolog.Nop(), service, 0, 0).Routes)

	server := &http.Server{Addr: address, Handler: router}
	go func() {
		time.Sleep(15 * time.Minute)
		_ = server.Close()
	}()
	_ = server.ListenAndServe()
}
