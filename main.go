package main

import (
	"log"
	"time"

	"flight-search-service-go/internal/handler"

	"github.com/gin-gonic/gin"
)

func main() {
	r := gin.Default()

	// The upstream API we fan out to (the one serving /test?time=N).
	h := handler.NewTestHandler("http://localhost:8080", 60*time.Second)

	r.GET("/test", h.Index)

	// Run on 8081 so we don't collide with the upstream at 8080.
	if err := r.Run(":8081"); err != nil {
		log.Fatalf("server failed: %v", err)
	}
}
