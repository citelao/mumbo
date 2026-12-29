# Review server

A throwaway Mumble server on the internet, so App Review has one to join. It runs on DigitalOcean's cheapest machine: $4 a month, billed only while it exists.

It needs a password, which you choose, and isn't on Mumble's public list. For local development, use `dev/mumble-server` instead.

## Set up

1. `brew install opentofu`
2. [Create a DigitalOcean API token](https://cloud.digitalocean.com/account/api/tokens).
   - Under "Custom Scopes", tick create, read, update and delete for both `droplet` and `firewall`. Accept any read-only scopes it adds.
   - It can change every droplet and firewall in your team, not just this one. If you have others, make a separate team for this.
   - `tofu destroy` needs it too, so don't let it expire before then.

## Use

```bash
cd dev/review-server
export DIGITALOCEAN_TOKEN=…   # from above
export TF_VAR_password=…      # what people type to join; if you skip this, tofu asks

tofu init                     # the first time
tofu apply                    # create it; ready about 5 minutes later
tofu output                   # the hostname and address

# Remove it
tofu destroy                  # remove it, and stop paying
```

- **Password:** letters, numbers and dashes. Changing it makes a new server, with a new hostname. `tofu destroy` needs one too, but any will do.
- **Hostname:** give reviewers this rather than the address. Apple tests on IPv6-only networks, where mumbo may not reach a bare IPv4 address. 
- **`terraform.tfstate`:** keep it until you've run `tofu destroy`, since that's how it knows what to remove. It contains the password, so Git ignores it.