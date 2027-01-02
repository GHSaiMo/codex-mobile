package main

import "context"

func observePredictions(context.Context, string, int) (func([]byte), func([]byte), func()) {
	return nil, nil, func() {}
}
