package config

import (
	"os"
	"strings"
)

type Config struct {
	AppDomain         string
	BindAddr          string
	Port              string
	DatabaseURL       string
	JWTSecret         string
	UploadDir         string
	DoitBaseURL       string
	DoitAPIKey        string
	DoitWebhookSecret string
	BrevoBaseURL      string
	BrevoAPIKey       string
	BrevoSenderEmail  string
	BrevoSenderName   string
	APKDownloadURL    string
}

func Load() Config {
	domain := strings.TrimSpace(os.Getenv("APP_DOMAIN"))
	domain = strings.TrimPrefix(domain, "https://")
	domain = strings.TrimPrefix(domain, "http://")
	domain = strings.TrimSuffix(domain, "/")

	bindAddr := envOrDefault("BIND_ADDR", "127.0.0.1")
	port := envOrDefault("PORT", "8080")
	senderEmail := envOrDefault("BREVO_SENDER_EMAIL", "noreply@"+domain)
	if domain == "" && os.Getenv("BREVO_SENDER_EMAIL") == "" {
		senderEmail = "noreply@localhost"
	}

	return Config{
		AppDomain:         domain,
		BindAddr:          bindAddr,
		Port:              port,
		DatabaseURL:       strings.TrimSpace(os.Getenv("DATABASE_URL")),
		JWTSecret:         strings.TrimSpace(os.Getenv("JWT_SECRET")),
		UploadDir:         envOrDefault("UPLOAD_DIR", "/opt/simpun/uploads"),
		DoitBaseURL:       strings.TrimRight(envOrDefault("DOIT_BASE_URL", "https://pay.doit.id"), "/"),
		DoitAPIKey:        strings.TrimSpace(os.Getenv("DOIT_API_KEY")),
		DoitWebhookSecret: strings.TrimSpace(os.Getenv("DOIT_WEBHOOK_SECRET")),
		BrevoBaseURL:      strings.TrimRight(envOrDefault("BREVO_BASE_URL", "https://api.brevo.com/v3"), "/"),
		BrevoAPIKey:       strings.TrimSpace(os.Getenv("BREVO_API_KEY")),
		BrevoSenderEmail:  senderEmail,
		BrevoSenderName:   envOrDefault("BREVO_SENDER_NAME", "Simpun"),
		APKDownloadURL:    strings.TrimSpace(os.Getenv("APK_DOWNLOAD_URL")),
	}
}

func envOrDefault(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}
