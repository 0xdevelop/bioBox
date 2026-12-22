package bb_api_mcp

import (
	"context"
	"errors"
	"net"
	"net/http"
	"strconv"
	"time"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_config"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_mcp/bb_api_config_mcp"
	"github.com/0xdevelop/xjbBox/xjb_log"
)

var mcpHTTPServer *http.Server

func StartAPIServiceWithMCP(apiCfgMCP *bb_api_config_mcp.APIConfigMCP) {
	if apiCfgMCP == nil {
		xjb_log.LogErrorf("MCP API config is nil")
		return
	}
	bb_api_config_mcp.CurrentAPICfgMCP = apiCfgMCP

	if apiCfgMCP.MCPTransportType == "" {
		apiCfgMCP.MCPTransportType = bb_api_config_mcp.MCPTransportTypeStreamableHTTP
	}
	if apiCfgMCP.MCPTransportType != bb_api_config_mcp.MCPTransportTypeStreamableHTTP {
		xjb_log.LogErrorf(
			"MCP transport [%s] is not supported; use [%s]",
			apiCfgMCP.MCPTransportType,
			bb_api_config_mcp.MCPTransportTypeStreamableHTTP,
		)
		return
	}
	if apiCfgMCP.Port < 1 || apiCfgMCP.Port > 65535 {
		xjb_log.LogErrorf("MCP API port must be between 1 and 65535")
		return
	}
	if apiCfgMCP.BindAddress == "" {
		xjb_log.LogErrorf("api_cfg.api_cfg_mcp.bind_address is required")
		return
	}

	muxRouter := http.NewServeMux()
	muxRouter.HandleFunc("GET /{$}", bb_api_common.HomeHandler)
	muxRouter.HandleFunc("GET /robots.txt", bb_api_common.RobotsHandler)
	mcpHTTP := newMCPHTTPHandler()
	muxRouter.Handle("POST /{$}", mcpHTTP)
	muxRouter.Handle("OPTIONS /{$}", mcpHTTP)
	muxRouter.HandleFunc("/", bb_api_common.HomeHandler)

	addr := net.JoinHostPort(apiCfgMCP.BindAddress, strconv.Itoa(apiCfgMCP.Port))
	listener, err := net.Listen("tcp4", addr)
	if err != nil {
		xjb_log.LogErrorf("Failed to start MCP server: %v", err)
		return
	}

	server := &http.Server{
		Addr:              addr,
		Handler:           muxRouter,
		ReadHeaderTimeout: 5 * time.Second,
	}
	mcpHTTPServer = server

	addr_show := addr
	is_pub_serving := false
	if apiCfgMCP.BindAddress == "0.0.0.0" {
		addr_show = net.JoinHostPort("127.0.0.1", strconv.Itoa(apiCfgMCP.Port))
		is_pub_serving = true

	}
	go func() {
		xjb_log.LogInfof("MCP server Run On  [http://%s] Remote On[http://%s] Pub Serving [%v]", addr_show, net.JoinHostPort(bb_api_config.LatestActiveIPWithLocal, strconv.Itoa(apiCfgMCP.Port)), is_pub_serving)
		if serveErr := server.Serve(listener); serveErr != nil &&
			!errors.Is(serveErr, http.ErrServerClosed) {
			xjb_log.LogErrorf("MCP server stopped unexpectedly: %v", serveErr)
		}
	}()
}

func StopApiServiceWithMCP() {
	if mcpHTTPServer == nil {
		xjb_log.LogInfof("MCP server is not running")
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	xjb_log.LogInfof("Shutting down MCP server...")
	if err := mcpHTTPServer.Shutdown(ctx); err != nil {
		xjb_log.LogErrorf("Error shutting down MCP server: %v", err)
	} else {
		xjb_log.LogInfof("MCP server stopped successfully")
	}
	mcpHTTPServer = nil
}
