# Disciple Tools Docker

Docker setup for Disciple Tools using Docker Hardened Images:

* https://hub.docker.com/hardened-images/catalog/dhi/wordpress
* https://hub.docker.com/hardened-images/catalog/dhi/mysql
* https://hub.docker.com/hardened-images/catalog/dhi/caddy
* https://hub.docker.com/hardened-images/catalog/dhi/nginx
* https://hub.docker.com/hardened-images/catalog/dhi/rclone

In addition to RustFS from DockerHub (https://hub.docker.com/r/rustfs/rustfs)

Choosing DHIs is to reduce the number of active CVE's on running images. 

In order to use images from `dhi.io` you need to create an account from the website, and then use `docker login dhi.io` to log-in.

## How to Install

### Get the source code

``` bash
git clone git@github.com:mnz88f/dt-docker.git
```

### Modify Caddyfile

You need to modify caddy/Caddyfile according to your needs. Replace localhost (4 occurances) with the domain name or IP address that will be used to access DT.
* If you are using your own tls certificates (for access on a LAN or remote-access VPN), place it at certs/server.crt and certs/server.key, or modify the path in the Caddyfile
* If you are accessing DT over the internet, use your server's FQDN for the domain name and remove `auto_https disable_certs`:

``` Caddyfile
{
	default_sni your.site.com
}

your.site.com:443 {
	reverse_proxy nginx:80
}

your.site.com:9000 {
	reverse_proxy rustfs:9000
}

your.site.com:9001 {
	reverse_proxy rustfs:9001
}
```

Caddy will create a trusted certificate for you using Let's Encrypt.

## Set up environment variables

Copy or move `.env-example` to `.env` and modify the variables. It is necessary to change the passwords and RustFS keys. These are mostly not going to be used day-to-day as you will create a different Wordpress login when it first starts. However the RustFS access key and secret key are used to log in to the RustFS console which you need for initially setting it up.

### Prepare the Wordpress Image

A wordpress docker image will be built in order to place files in wordpress with the correct ownership and permission (the Disciple Tools theme, plugins, custom certificate authorities). The dockerfile is at `wordpress/Dockerfile` and is based on `7.1.5-debian-php8.5-fpm`.

Before building the Dockerfile, first prepare the files to be included in the image. A script is provided to download and extract the DT theme:

``` bash
cd wordpress
bash download_dt_theme.sh
```

This places the theme in `wordpress/themes`. You may also download plugins and place them in `wordpress/plugins`. Later, you should be able to download updates from the Wordpress admin console. If you are using your own certificate and certificate authority, it is necessary to let Wordpress trust that certificate. Place the public key for your CA in `wordpress/ca-certificates`. If you use a self-signed certificate, I believe it will work if you place a copy of the public key (`.crt`) for that certificate in the same `wordpress/ca-certificates` folder.

Then build the image at `wordpress/Dockerfile`. The easiest way is to go to the root folder and run `docker compose build wordpress`.

To update wordpress in the future, use a different image in place of `7.1.5-debian-php8.5-fpm` in the Dockerfile (2 occurrences), or update from the Wordpress admin console.

## Prepare the RustFS bucket

At this point, start up the service: `docker compose up -d`. You can check the status of the running services using `docker compose ps`.

Open your browser and point to the RustFS console: `<site domain or ip>:9001`. Log in using your RUSTFS_ACCESS_KEY (as the login) and RUSTFS_SECRET_KEY (as the password).

Create a new bucket. Any name is okay. I use `dt-bucket`.

## Set up Wordpress

Now open wordpress at `<site domain or ip>:443` (or just `<site domain or ip>`). You will need to first create a user.

Then in the Wordpress admin console, go to `Appearance -> Themes` and activate Disciple Tools. It should send you to the DT wizard, where you can run through the initial setup of Disciple Tools.

Once this is done and you have Disciple Tools open, go back to the admin console using the gear in the top-right, followed by `Admin` (or go to `<site domain or ip>/wp-admin/`). Go to `Settings (D.T)` -> `Storage` to set up storage. Choose the following:
* Enabled: true
* Provider: MinIO
* Access Key: <RUSTFS_ACCESS_KEY>
* Secret Key: <RUSTFS_SECRET_KEY>
* Region: default
* Bucket: dt-bucket (or whatever name you used)
* Endpoint: https://\<site domain or ip\>:9000
* Path-style endpoint: true

Save the connection and test it. If it worked, great! If not, most often the tricky part has seemed to be the tls certificates, and making sure Wordpress (php) can send requests to the endpoint without a certificate error. I believe that the endpoint needs to be accessible both from the Wordpress service (for upload, delete, etc), as well as from the client browser (for viewing images), so an internal (ie localhost or docker) hostname can't be used here.

## Activate plugins

If you added plugins by placing them in `wordpress/plugins`, go to `Plugins -> installed Plugins` and activate them.

## Transfering S3 storage bucket from another provider

``` bash
sudo apt install rclone
```

Create the folder `~/.config/rclone` and edit the file `~/.config/rclone/rclone.conf`. In this example the previous provider is MinIO:

```
[minio]
type = s3
provider = Minio
access_key_id = <ACCESS_KEY_FOR_MINIO>
secret_access_key = <SECRET_KEY_FOR_MINIO>
endpoint = https://<previous-domain-or-ip>:9000
region = default

[rustfs]
type = s3
provider = Other
access_key_id = <RUSTFS_ACCESS_KEY>
secret_access_key = <RUSTFS_SECRET_KEY>
endpoint = https://<new-domain-or-ip>:9000
region = default
```

Then run the following, modifying bucket names as needed:
```
rclone sync minio:dt-bucket rustfs:dt-bucket
```

## Creating Backups

Two Docker Compose services (`mysql-backup` and `rclone`) have the profile "backup" and are for creating backups of the database and RustFS s3 storage. Rather than starting these services directly, use the `backup.sh` script to generate backups.

The script keeps up to 14 backups per month (adjusted using KEEP_LAST variable in the script), plus the most recent backup every month (indefinitely). The script is simple and doesn't do anything special regarding a full disk or things that may cause a failure. It prints logs to stdout. Backups are stored in `backups/db` and `backups/s3`.

The script needs to be run as root, because it needs to be able to change ownership of files from the 65532 user used in the container.

The script should be run daily, using cron. To run daily at 4am, edit your crontab using `crontab -e`:

```
0 4 * * * /path/to/your/backup.sh
```

## Restoring from a Backup

The backups created by the backup script should be of the form:
``` bash
backups/db/2026-12-14_095358.tar.gz
backups/s3/2026-12-14_095358.tar.gz
```

To restore, run `restore.sh` as root:
```
sudo ./restore.sh -db backups/db/2026-12-14_095358.tar.gz -s3 backups/s3/2026-12-14_095358.tar.gz
```

After a confirmation this should top Wordpress, restore the database as/or s3 storage, and then restart Wordpress.
