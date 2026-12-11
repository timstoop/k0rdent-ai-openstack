// wspush writes the case 5 workspace image to MSR from the Mac: TLS pinned to the site CA (MSR_CA, PEM), traffic
// through the SOCKS tunnel (HTTPS_PROXY), robot login from PUSH_USER/PUSH_PW. Nothing secret is written to disk.
//
//	wspush push <image.tar> <target ref>            push a whole image tarball
//	wspush append <base ref> <layer.tar> <target>   append one layer to a base already in MSR (only the layer travels)
//
// Prints "RESULT ref=<repo>@<digest> seconds=<n>".
package main

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net/http"
	"os"
	"time"

	"github.com/google/go-containerregistry/pkg/authn"
	"github.com/google/go-containerregistry/pkg/name"
	v1 "github.com/google/go-containerregistry/pkg/v1"
	"github.com/google/go-containerregistry/pkg/v1/mutate"
	"github.com/google/go-containerregistry/pkg/v1/remote"
	"github.com/google/go-containerregistry/pkg/v1/tarball"
	"github.com/google/go-containerregistry/pkg/v1/types"
)

func main() {
	if len(os.Args) < 2 {
		fail("usage: wspush push <image.tar> <target> | wspush append <base> <layer.tar> <target>")
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM([]byte(os.Getenv("MSR_CA"))) {
		fail("MSR_CA holds no PEM certificate")
	}
	tr := http.DefaultTransport.(*http.Transport).Clone() // keeps ProxyFromEnvironment (socks5 HTTPS_PROXY)
	tr.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	auth := authn.FromConfig(authn.AuthConfig{Username: os.Getenv("PUSH_USER"), Password: os.Getenv("PUSH_PW")})
	opts := []remote.Option{remote.WithTransport(tr), remote.WithAuth(auth), remote.WithJobs(4)}

	var img v1.Image
	var target string
	var err error
	switch {
	case os.Args[1] == "push" && len(os.Args) == 4:
		target = os.Args[3]
		img, err = tarball.ImageFromPath(os.Args[2], nil)
		check(err)
	case os.Args[1] == "append" && len(os.Args) == 5:
		target = os.Args[4]
		baseRef, err := name.ParseReference(os.Args[2])
		check(err)
		base, err := remote.Image(baseRef, append(opts, remote.WithPlatform(v1.Platform{OS: "linux", Architecture: "amd64"}))...)
		check(err)
		mt, err := base.MediaType()
		check(err)
		lmt := types.DockerLayer
		if mt == types.OCIManifestSchema1 {
			lmt = types.OCILayer
		}
		layer, err := tarball.LayerFromFile(os.Args[3], tarball.WithMediaType(lmt))
		check(err)
		img, err = mutate.AppendLayers(base, layer)
		check(err)
	default:
		fail("usage: wspush push <image.tar> <target> | wspush append <base> <layer.tar> <target>")
	}
	ref, err := name.ParseReference(target)
	check(err)
	d, err := img.Digest()
	check(err)
	start := time.Now()
	check(remote.Write(ref, img, opts...))
	fmt.Printf("RESULT ref=%s@%s seconds=%d\n", ref.Context().Name(), d, int(time.Since(start).Seconds()))
}

func check(err error) {
	if err != nil {
		fail(err.Error())
	}
}

func fail(msg string) {
	fmt.Fprintln(os.Stderr, "wspush:", msg)
	os.Exit(1)
}
