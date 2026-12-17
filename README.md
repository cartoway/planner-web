# Planner
Organizing Routes with numerous stops. Based on [OpenStreetMap](http://www.openstreetmap.org).

## Installation

1. [Project dependencies](#project-dependencies)
2. [Install Bundler Gem](#install-bundler-gem)
3. [Install Node modules](#install-node-modules)
4. [Requirements for all systems](#requirements-for-all-systems)
5. [Install project](#install-project)
6. [Configuration](#configuration)
7. [Background Tasks](#background-tasks)
8. [Initialization](#Initialization)
9. [Running](#running)
10. [Running on producton](#running-on-production)
11. [Launch tests](#launch-tests)

### Project dependencies

#### On Ubuntu

Install Ruby (> 2.2 is needed) and other dependencies from system package.

For example, with __Ubuntu__, follows this instructions:

To know the last version, check with this command tools

    apt-cache search [package_name]

First, install Ruby:

    sudo apt install ruby2.3.7 ruby2.3.7-dev

Next, install Postgresql environement:

    sudo apt install postgresql

You need some others libs:

    sudo apt install libz-dev libicu-dev build-essential g++ libgeos-dev libgeos++-dev

__It's important to have all of this installed packages before installing following gems.__

### Install Node modules

In addition to gems, node modules must be installed for Javascript files.
To install all dependencies, run the following command after installing yarn:

    yarn install

All packages will be available through _node_modules_ directory.

If a npm package includes assets, they must be declared in the _config/initializers/assets.rb_ file:

    Rails.application.config.assets.paths += Dir["#{Rails.root}/node_modules/package/asset_dir"]

## Configuration

### Background Tasks
Delayed job (background task) can be activated by setting `Planner::Application.config.delayed_job_use = true` it's allow asynchronous running of import geocoder and optimization computation.

## Initialization

Check database configuration in `config/database.yml` and from project directory create a database for your environment with:

As postgres user:

    sudo -i -u postgres

Create user and databases:

    createuser -s [username]
    createdb -E UTF8 -T template0 -O [username] dev
    createdb -E UTF8 -T template0 -O [username] test

As normal user, we call rake to initialize databases (load schema and demo data):

    rake db:setup

### Override variables
Default project configuration is in `config/application.rb` you can override any setting by create a `config/initializers/your_config.rb` file and override any variable.

External resources can be configured trough environment variables:
* POSTGRES_APP_USER, default: 'planner'
* POSTGRES_APP_PASSWORD
* POSTGRES_APP_DB', default: 'planner-test', 'planner-dev' or 'planner-prod'
* REDIS_HOST', default: 'localhost', production environment only
* OPTIMIZER_URL, default: 'http://localhost:1791/0.1'
* OPTIMIZER_API_KEY, default: 'demo'
* GEOCODER_URL, default: 'http://localhost:8558/0.1'
* GEOCODER_API_KEY, default: 'demo'
* ROUTER_URL, default: 'http://localhost:4899/0.1'
* ROUTER_API_KEY, default: 'demo'
* HERE_APP_ID
* HERE_APP_CODE
* DEVICE_TOMTOM_API_KEY

## Running

Start standalone rails server with:

    rails server

Start Webpack to auto-compile JS assets (and reload browser on change):

    ./bin/webpack-dev-server

Enjoy at [http://localhost:8080](http://localhost:8080)

To run both server in on command, you can launch Guard (configuration in _Guardfile_):

    guard

Start the background jobs runner with

    ./bin/delayed_job run

Or set the use of delayed job to false in your app config:

    Planner::Application.config.delayed_job_use = false

## Running on production

Setup assets:

    rake i18n:js:export
    rake assets:precompile

## Launch tests

    rake test
    rake test:backend    # models, API, controllers without assert_select, …
    rake test:frontend   # views, helpers, assert_select, Lookbook, …

Prefer `planner-dev-test` / `planner-dev-test backend|frontend` when the test DB is the Docker `db` service.

`test:backend` / `test:frontend` write SimpleCov under `coverage/backend` and `coverage/frontend` (no 84% check). Merge and enforce the threshold with:

    rake coverage:collate

If you focus one test only or for any other good reasons, you don't want to check i18n and coverage:

    rake test I18N=false COVERAGE=false

## Translation

Add new locale:
* Update `config/application.rb`
* Require the translation assets into `app/assets/javascripts/application.js`


### SSO with Microsoft Entra ID (Azure AD)

Single Sign-On (SSO) with Microsoft Entra ID is optional and only enabled when Azure credentials are provided.

#### 1. Application registration in Entra

In the Microsoft Entra / Azure portal:

1. Create an **App registration** for Planner: **Enterprise apps** > **New application** > **Create your own application**. Complete the form
2. **App registrations** > **All applications** > **\<YourAppName\>** > **Certificates & secrets** > **New client secret** > Set a name and an expiration date. Note the secret.
3. Return to **App registrations** > **All applictions** > **\<YourAppName\>** > **Authentication (Preview)** > **Add Redirect URI** > **Web** > Configure the **redirect URI** (Web) to match your deployment URL, for example:
   - Development: `http://localhost:3000/users/auth/entra_id/callback`
   - Production: `https://your-domain.example.com/users/auth/entra_id/callback`
4. Return to **App registrations** > **All applications** > **\<YourAppName\>** > Note the Application (client) ID and the Directory (tenant) ID

> The callback path `/users/auth/entra_id/callback` is defined by Devise/OmniAuth (`omniauth_providers: [:entra_id]` and `OmniauthCallbacksController#entra_id`).

#### 2. Environment variables

Set the following environment variables (they are also declared in `.env.template` and used in `docker-compose.yml`):

* `AZURE_CLIENT_ID` – Entra application (client) ID
* `AZURE_CLIENT_SECRET` – Entra client secret
* `AZURE_TENANT_ID` – Entra directory (tenant) ID

#### 3. Usage in the application

* The user can use the SSO sign-in and link/unlink their account through the user form.


# Docker
## Prerequisite

Install Docker Engine : [https://docs.docker.com/engine/install/](https://docs.docker.com/engine/install/)

## Building
```
docker compose build
```

## Settings
Copie and update settings.
```
cp .env.template .env
cp config/environments/production.rb docker/
```

Edit `.env` and set values for all request ones, flagged with "Should be set".

The two last lines are specific for https, these should be commented if no SSL certificate is setup
```
# config.action_dispatch.cookies_same_site_protection = :none
# config.session_store :cookie_store, key: '_cartoway_session', same_site: :none, secure: true
```

For dev setup, enable the `docker-compose-dev.yml` by enabling it in .env file.
```yaml
COMPOSE_FILE=docker-compose.yml:docker-compose-postgres.yml:docker-compose-dev.yml
```

## Initializing database

```
docker compose up -d db
docker compose run --rm web bundle exec rake db:schema:load
docker compose run --rm web bundle exec rake db:seed
```

Update the database schema after version update with
```
docker compose run --rm web bundle exec rake db:migrate
```

## Run

```
docker compose up -d
```

## Dev in Docker

To reset the instance
```
docker compose down -v
docker compose run --rm web bundle exec rake db:setup
docker compose up -d
```

Update the `db/structure.sql` file
```
docker compose run --rm web bundle exec rake db:structure:dump
```

## Dev in Docker through VSCode

* Install [Visual Studio Code](https://code.visualstudio.com/download)
* Install the following extensions : Docker & Dev Containers
* Press F1 > Select command "Dev Containers: Open Folder in Container..."
* Select this repository
* You should now be able to edit, commit and push from the container

## Tests in Docker

Prepare for tests:
```
docker compose exec --user postgres db psql planner -c "CREATE DATABASE test OWNER planner;"
RAILS_ENV=test docker compose run --rm web bundle exec rake i18n:js:export
RAILS_ENV=test docker compose run --rm web bundle exec rake assets:precompile
```

Run tests:
```
RAILS_ENV=test docker compose run --rm web rake test I18N=false COVERAGE=false
```

## Lookbook visual regression (Playwright)

Screenshots of Lookbook design-system previews are compared in CI (`lookbook_visual` job). **You do not update snapshots on every change** — only when you intentionally change how a covered preview looks (CSS, components, preview templates). Regenerate PNGs with `--update-snapshots`, review the diff, and commit them in the same PR.

- **Host Linux:** [visual-regression/README.md](visual-regression/README.md)
- **Devcontainer Docker:** `.devcontainer/visual-regression.sh test` / `report` / `update` (see [visual-regression/README.md](visual-regression/README.md) section *From the devcontainer*).

## Optional Compose overlays

Add any of these to `COMPOSE_FILE` in `.env`:

* `docker-compose-rustfs.yml` — S3-compatible photo storage (RustFS)
* `docker-compose-sopac.yml` — Sopac RabbitMQ consumer
* `docker-compose-superset.yml` — analytics (see below)
* `docker-compose-qr-shortener.yml` — URL shortener

## Analytics

Analytics can be enabled by adding `docker-compose-superset.yml` to the `COMPOSE_FILE` variable into `.env` file, and set values for at least `SUPERSET_SECRET_KEY` and `SUPERSET_ADMIN_PASSWORD`.

Then go to Superset at http://localhost:8088 and setup dashboard.

Add cron every hour to historyze relevant data
```
0 * * * * cd planner-web && docker compose run --rm web bundle exec rake db:history:historize
```

## Documentation
REST API **0.1** (integrations):
* Getting started: `public/api/0.1/getting-started.md` (served at `/api/0.1/getting-started.md`) — happy path, pitfalls, CSV
* Machine-readable Swagger 2.0: `GET /api/0.1/swagger_doc` (generated dynamically from Grape)
* Code samples: `public/api/0.1/examples/{curl,python,php,ruby}/`
* Postman / Insomnia: `public/api/0.1/examples/postman/` (collection v2.1; Insomnia imports the same file)

REST API **100** is a small additive surface (`GET /api/100/swagger_doc`). Combine it with 0.1; it does not replace it.

The Web API (`/api-web/0.1`, iframe views) is statically generated during `rake assets:precompile` (`GET /api-web/0.1/swagger_doc.json`). Authenticate with `api_key` / `Api-Key`, or mint `POST /api/0.1/embed_tokens` and pass `embed_token` / `Authorization: Bearer`.
