package main

import (
	"context"
	"slices"
	"time"

	"github.com/majd/ipatool/v2/pkg/appstore"
)

type purchasedApp struct {
	ID           int64  `json:"id"`
	BundleID     string `json:"bundleId"`
	Name         string `json:"name"`
	PurchaseDate string `json:"purchaseDate,omitempty"`
}

func (c *core) purchasedApps(platformName string) (any, error) {
	account, err := c.account()
	if err != nil {
		return nil, err
	}

	platform, err := appstore.ParsePlatform(platformName)
	if err != nil {
		return nil, err
	}

	out, err := c.store.OwnedApps(appstore.OwnedAppsInput{
		Account: account,
		Page:    1,
		Limit:   appstore.MaxOwnedAppsLimit,
	})
	if err != nil {
		return nil, err
	}

	apps := []purchasedApp{}

	for _, app := range out.Results {
		if app.ID == 0 || !runsOn(app.Platforms, platform) {
			continue
		}

		item := purchasedApp{ID: app.ID, BundleID: app.BundleID, Name: app.Name}
		if !app.PurchaseDate.IsZero() {
			item.PurchaseDate = app.PurchaseDate.UTC().Format(time.RFC3339)
		}

		apps = append(apps, item)
	}

	logInfo("Found %d purchased apps for this device", len(apps))

	return apps, nil
}

func runsOn(platforms []appstore.Platform, device appstore.Platform) bool {
	if len(platforms) == 0 || slices.Contains(platforms, appstore.PlatformUnknown) {
		return true
	}

	if slices.Contains(platforms, device) {
		return true
	}

	return device == appstore.PlatformIPad && slices.Contains(platforms, appstore.PlatformIPhone)
}

type artworkResult struct {
	URL string `json:"url"`
}

func (c *core) appArtwork(ctx context.Context, args appArgs) (any, error) {
	account, err := c.account()
	if err != nil {
		return nil, err
	}

	platform, err := appstore.ParsePlatform(args.Platform)
	if err != nil {
		return nil, err
	}

	out, err := c.store.ListVersions(appstore.ListVersionsInput{
		Context:  ctx,
		Account:  account,
		App:      appstore.App{ID: args.AppID, BundleID: args.BundleID},
		Platform: platform,
	})
	if err != nil {
		return nil, err
	}

	return artworkResult{URL: out.ArtworkURL}, nil
}
