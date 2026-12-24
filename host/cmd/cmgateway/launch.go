package main

import (
	"errors"
	"fmt"
)

type launchReport struct {
	Enabled      bool
	Active       bool
	Ready        bool
	Message      string
	LoginMessage string
}

func (g *gateway) launchCommand(action string) error {
	switch action {
	case "enable", "disable", "status":
		report := g.launchProfile(action)
		fmt.Println(report.Message)
		if report.Ready {
			return nil
		}
		return errors.New("shared launch is not ready")
	default:
		return errors.New("usage: cmgateway shared-launch enable|disable|status")
	}
}
