package main

import (
	"log"
	"wtt-youtube-organizer/cmd/wtt-youtube-organizer/delete_cmd"
	"wtt-youtube-organizer/cmd/wtt-youtube-organizer/matchfinder_cli"
	"wtt-youtube-organizer/cmd/wtt-youtube-organizer/wtt_cmd"
	"wtt-youtube-organizer/utils"

	"github.com/spf13/cobra"
)

func NewCommand() *cobra.Command {
	cmd := &cobra.Command{
		Use:   utils.MainCommand,
		Short: "CLI for WTT YouTube match extraction, official WTT alignment, and database management",
		Args:  cobra.MinimumNArgs(0),
		RunE: func(cmd *cobra.Command, args []string) error {
			return cmd.Help()
		},
	}
	cmd.AddCommand(matchfinder_cli.NewCommand())
	cmd.AddCommand(delete_cmd.NewCommand())
	cmd.AddCommand(wtt_cmd.NewCommand())
	return cmd
}

func main() {
	err := NewCommand().Execute()
	if err != nil {
		log.Fatalf("Failed to execute command : %v", err)
	}
}
