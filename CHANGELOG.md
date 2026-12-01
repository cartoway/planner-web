# Changelog

## V111.0.0
  ### Added
  - Operations: day-of-delivery execution layer, separate from planning.
    Planning keeps the tour plan; an Operation is a dated snapshot (routes/stops) that owns status, ETA, proofs, driver send, mobile, telematics, and recipient tracking — replacing planning-side stop status, send/clear, and mobile v1.
    Requires Deliver `has_operations`.
    - Publish / sync / close / cancel from planning; card index and mobile-friendly show; vehicle-colored tour borders; status/quantity headers; map markers filtered by status; GPS accuracy halo
    - Planning sidebar execution card with progress, on-demand sync preview, and badges
    - Sync modal aligned with route edits; reject past operation dates
    - Board: stop search (name, ref, street, city), status chips including en-route
    - Publish / transmit: editable contact lists, per-route email or SMS choice
    - Driver mobile views using operation snapshots
      - In-page camera for several proof photos in one session, with torch toggle
      - iOS navigation app picker (Apple Maps, BeNav, Google Maps, Waze)
    - Optional GPS on delivered / exception / undelivered
    - Public delivery tracking for recipients (contact, delayed departure before leave, status timeline)
    - Delivery note when planned and actual quantities diverge
    - Deliver demo simulation
    - Export as XLSX (translated headers, stop custom attributes, depot rows, unlabeled stops, recipient tracking links) and ZIP (WeasyPrint PDFs, per-stop media folders)
    - Live vehicle position and stop status on show via Turbo Streams
    - Historized ops: Postgres write guard (12h offline grace for mobile flushes); hide send-to-driver on closed tours
    - API 0.1: publish/sync/close/cancel, list/show/map/search, route status/position/transfer, stop status/quantities/media
  - API-web: sign in with header `Api-Key` (same as REST) or a short-lived `embed_token` (`POST /api/0.1/embed_tokens`; query, `Embed-Token`, or `Authorization: Bearer`). Optional `origin` sets CSP `frame-ancestors`.
    - Postman / Insomnia examples for embed-token auth
  - REST API: OpenAPI 3.0 at `GET /api/0.1/openapi.json` and `GET /api/100/openapi.json` (`?scope=happy_path` is the getting-started flow; `?scope=core` drops admin and devices; operations tagged `happy_path` / `core` / `admin` / `devices`)
  - API 0.1: `GET /jobs` and `GET /jobs/:id` with `status` running/queued/working/failed/succeeded/killed (last job remembered on the customer, including while queued or working)
  - API 0.1 and 100: optional pagination on `GET /destinations` (`page` / `per_page` envelope)
  - Destination email: Grape API, CSV import/export, planning/route spreadsheet columns; shown on stop popups and operation fiches
  - Destination notifications: approach SMS `{URL}` tracking link; `{QUANTITIES}` with unit labels; `{VEHICLE_NAME}` / `{PHONE_NUMBER}`; email/SMS recorded on the stop timeline without changing status
  - Customer SMS: separate mail vs SMS toggles; configurable `sms_sender_name` (3–11 alphanumeric characters)
  - Regulatory rests: cumulative driving-time breaks on vehicle usages / sets, auto-placed on routes, locked to the set
  - Roles: space permissions (view / form / actions per resource) replace the forms/operations matrix; separate `planning_toolbar` permissions
    - Space-gated bulk actions: clear-all-visits, delete destinations by tags
  - Layout v2 enabled by default for new and existing users (classic still available via preference)
    - v2 card indexes for plannings (stat compare), operations in the left menu, fleet stores, deliverable units, dense vehicle-usage-set cards
    - Debounced list filters, primary count badges, visit totals on destination cards, Maskito time/duration fields
  - Customer tracking options under Suivi; GPS position retention (`vehicle_position_retention_days`) and OperationStop proof retention (`proof_retention_days`)
  - Optional RustFS (S3-compatible) object storage in Docker / devcontainer
  - Docker / ops: PostgreSQL 18 (`postgis/postgis:18-3.6`); Delayed Job split into `common` and `optimizer` workers (`DELAYED_JOB_REPLICAS` / `DELAYED_JOB_OPTIMIZER_REPLICAS`); SMTP from environment; Superset 5

  ### Changed
  - Planning optimizer dialog: hide cancel until the job is transmitted to the solver, and when it has failed
  - Optimizer: a failed job no longer blocks the planning; the customer keeps the last job per type (`blocking_job` rejects conflicting writes)
  - REST API 0.1: unify error bodies: `{ message, status }` (import HTTP 422 may add `errors`)
  - REST docs: clarify API 0.1 vs 100, hide deprecated aliases, document `enable_store_stops` and vehicle usage `active`
  - Driver send/clear goes through Operations instead of planning routes
  - Planning: execution panel above global tools; removed route status filters and obsolete unassigned/active stop filters
  - Route `cost_time`: includes arrival service time, excludes rest duration; clear cost stats when vehicle usage rates are removed
  - Regulatory rests kept when only regulatory parameters change; `service_time_start` sent as rest `initial_offset` to optimizer-api
  - Customer form: shared ETA gaps under Notifications; mail/SMS enable toggles admin-only; client settings behind admin extended-options; `enable_references` removed from the customer form (admin API unchanged)
  - UI and CanCan gated by role space permissions
  - Destination import rolls back the whole transaction on failure; duplicating a customer copies operations and enforces vehicle usage set limits
  - v2 Turbo: keep page CSS and form-sidebar history across `#main`; network failures as bottom-right toasts
  - Stricter email-list validation (vehicles/destinations); reject consecutive dots in local/domain parts
  - Brevo tags via `X-SIB-API` instead of `X-Mailin-Tag`
  - API delete-by-tags: bulk SQL deletes and scoped route reindex (avoids per-visit planning walk)

  ### Fixed
  - Planning:
    - eye-hidden routes stay off the map after move or stop activation
    - lasso no longer disappears on form save
    - waiting cursor no longer stuck after optimization
    - move-stops modal validate after Turbolinks save
    - refresh when opening edit while an optimization finishes
    - stale map traces after overlapping route GeoJSON loads
    - out-of-route highlight; synchronize / rests / polyline edge cases
  - Destinations v2: GeoJSON on DISTINCT search scopes; responsive filters while reloading; counters stay in sync
  - v2 fleet/store CSV import errors; spreadsheet column reorder persisted on export; sidebar back/forward and shareable `/new`
  - Connection email no longer resent on every save of unconfirmed users
  - API: `store_reloads` and `default_capacity` no longer silently dropped
  - WebView GPS sentinels no longer overflow Postgres doubles

  ### Breaking
  - REST planning routes/stops no longer expose field `status` / `status_code` / ETA (use `/api/0.1/operations` instead)
  - Removed `PATCH /api/0.1/plannings/:id/update_stops_status`
  - Removed Cartoway Field device (`fleet` / `fleet_demo`), its API endpoints, reporting UI, and `DEVICE_FLEET_ADMIN_API_KEY`
  - Telematics stop status (TomTom, Praxedo, …) writes to Operations (`POST /operations/:id/fetch_device_status`); removed planning `fetch_stops_status` / web `update_stops_status`
  - Planning no longer sends tours to drivers: removed planning send/clear and planning mobile v1; driver links and mobile v2 require an open operation route
  - Delivery proofs and stop custom attributes live on operation stops only (removed from planning popups, destination form, and planning/route spreadsheet export)
  - Dropped Deliver email/SMS clear endpoints
  - Removed obsolete planning destination / driver SMS endpoints (SMS goes through Operations only)
  - Cartoway Deliver (`has_operations`) required again for Operations API and UI
  - Docker PostgreSQL 18: data volume path is `/var/lib/postgresql` (not `…/data`); migrate or recreate existing `pg_data` volumes on upgrade

## v110.0.4
  ### Fixed
  - Planning / route spreadsheet export: send columns and skips in a POST body instead of the query string, so large column lists no longer hit Puma’s 10KB `QUERY_STRING` limit

## v110.0.3
  ### Fixed
  - Destination import (API JSON): reimporting tagged destinations onto existing planning routes no longer raises `StaleObjectError` on Route

## v110.0.2
  ### Added
  - Mobile / iOS: navigate tries Benav first, then falls back to Apple Maps when Benav is not installed

  ### Fixed
  - Mobile / iOS: SMS links percent-encode the body (spaces as `%20`) so the message opens correctly

## v110.0.1
  ### Fixed
  - Planning:
    - applying an optimization result no longer raises `StaleObjectError` / loses active stops when moving stops afterwards
    - stop popups / move dropdown list all planning vehicles after optimization (not only the updated or visible routes)
    - prevent duplicated stop markers (notably with clustering) when concurrent route geojson loads overlap
    - moving a stop onto a hidden route no longer reveals that route’s trace or points
    - moving a stop to a hidden / non-displayed route no longer puts every route panel in a loading spinner
    - stop popup: "send to unassigned" keeps a valid out-of-route id after moving onto a hidden route

## v110.0.0
  ### Added
  - Customers index: users list dropdown per customer
  - Planning: extract inactive stops from vehicle routes to unassigned via a dedicated modal
  - Destination import:
    - Place rest stops on routes from CSV (a unique rest per route)
    - Optional vehicle usage set on the import form (blank by default: new plannings use the account first set, existing plannings keep theirs; a selected set is applied on create and update)
    - Coerce and validate CSV column types (`type:` metadata) before bulk import
  - Persistent order for vehicle usages:
    - Drag-and-drop reorder on the index page
    - Planning routes sorted by that order
    - Vehicle usage sets import/export: optional `index` column
  - Customer-level default map markers per type
  - Planning states history: capture structural snapshots on mutations and reapply a previous state from the UI
    - Grouped by category (bulk, route group, individual changes), with up to 10 saved states per planning and up to 3 pinned states preserved across pruning
    - History modal shows the same route-data statistics as the planning header, with deltas vs the current planning (lower is better, except active stops count)
    - Pin, two-step delete, and full planning reload on reapply
  - Planning: focus active rests without geolocation on their driving leg
    - Popup placed along the leg using a time-based ratio (leave previous → rest start / drive to next), without marker-height offset
    - At route extremities without start/end store: focus the previous/next stop instead; hide the map-marker button when the route has only a rest and no depot
  - Lookbook: design system preview UI on the Cartoway v2 shell
    - Component previews (foundation, buttons, forms, tables, layout chrome, overlays, navigation, planning sidebar)
    - Dual HAML/ERB scenario templates with inspector source panels
    - Visual regression tests for Lookbook previews
  - V2 application layout: Bootstrap 5 chrome with turbo-frame form sidebar, slide panels, and shared floating controls (`floating-btn`, `xl-floating-button`)
  - Destinations index (v2): full-page MapLibre map with collapsible list overlay and destination edit form in the right sidebar
    - Key:value filtered search, paginated turbo-frame list, and user-configurable columns
      (default: name, street, postalcode, city, geocoding, and the first deliverable unit; at most 8 active)
    - Map markers via GeoJSON bbox loading; cluster / de-cluster viewport toggle (same icons as planning v1)
    - Row selection, bulk delete, and highlight from map pin or `highlight_destination_id` deep link
    - Coordinate editing on the background map: crosshairs toggle, placement mode (hidden list, centred cancel button), sync with lat/lng fields
    - User preference to switch between classic (default) and v2 destinations list
    - Per-page size dropdown and sticky list header
    - Colorized geocoding accuracy in the list
    - Vector overlay layers and map style / layers control
  - Planning optimization dialog: show the current resolution phases (independent sub-problems, splitting, dichotomous, resolution)
  - Vehicle usage visit/destination duration coefficients
  - Custom attributes: optional visibility on mobile (visit, vehicle, and route)
  - Extra dashboard for resellers

  ### Changed
  - Sopac: migrate from api to message broker
  - the stop-tools map marker button bring the associated marker to the front
  - Move stops modal: None / Reverse / All selection buttons and improved list padding
  - Destination import: on a new empty planning, place the automatic rest at the end of the route when no rest stop is provided in the import
  - Planning sidebar: unified `map_marker?` flag to decide when the map-marker button is shown for any stop

  ### Fixed
  - Planning edit: `automatic_insert` on all unassigned stops no longer skips every other stop
  - Route compute: place unlocated rests on the driving leg at the latest feasible time when starting at the next stop would fall outside the rest window
  - Route compute: `out_of_skill`, `out_of_max_reload`, `out_of_force_position`, `out_of_capacity`, `out_of_max_ride_distance`, and `out_of_max_ride_duration` flags on `route_data` now set and reset correctly on recompute
  - Planning map: recenter on the stop when its popup overflows the visible map area (including under the sidebar)
  - Planning duplicate: reset the customer `plannings_count` counter after duplication
  - Vehicle usage custom attributes description are now correctly displayed
  - Planning edit: enable the route optimize button after moving stops onto a previously empty route
  - Dashboard plannings card was not responsive with tags
  - Vehicle usage form: inherited customer router options show the correct yes/no default
  - Planning/route spreadsheet export no longer breaks when saved stop-type settings are scattered
  - Route stop indices: duplicate or gapped indices are repaired on compute
  - Optimization: send a time cost of 1 when all vehicle costs are zero
  - Vehicle usage set: changing a default only outdates routes that still inherit that value
  - Writes (API and UI) during an ongoing optimization are consistently rejected
  - Customer form: non-admin router select lists only the profile routers

## V109.0.3
  ### Fixed
  - Planning edit: hide/show a route via the eye icon no longer throws a sortable initialization error

## V109.0.2
  ### Added
  - Planning edit: mouse wheel scrolling while drag-and-dropping stops in the sidebar

  ### Fixed
  - Planning edit: restore auto-scroll when drag-and-dropping stops near the sidebar edges

## V109.0.1
  ### Changed
  - Bundle Superset entrypoint and initialization assets in Docker image for production startup

  ### Fixed
  - Route vehicle selector displayed untranslated router names on load and required two clicks to open

## V109.0.0
  ### Added
  - Import: Order destination/visits in planning routes using index field [#626](https://github.com/cartoway/planner-web/pull/626)
  - API: Expose route ref [#626](https://github.com/cartoway/planner-web/pull/626)
  - Introduce Roles & Preferences as JSON-like dictionaries for permissions and visual preferences:
    - Define permissions on Customer, Planning, Route, Stop, Destination/Visit, VehicleUsageSet/VehicleUsage/Vehicle, and Tag
    - Default permissions on new roles are restrictive; the default initial role keeps the previous behavior and is applied to every existing user
    - Customizable route stop labels
    - Planning data can be computed on visible routes only
  - Individual stops can be locked to a route
  - Add a button to duplicate the current planning
  - Introduce `strict_within_timewindows`: both the start and end of a visit must occur within the time window (previously only the start was checked). This is the default behavior for new customers
  - Add progressive route loading for medium-sized plannings
  - Stops in routes can be activated or deactivated at the planning level
  - Planning-level alerts
  - API: Expose `stop_visit` and `stop_store` as `object_class` values for CustomAttributes (legacy `stop` value remains supported)

  ### Changed
  - Improve planning summary CSV export performance [#626](https://github.com/cartoway/planner-web/pull/626)
  - JSON Import: visits nested within a single destination belong to the same destination [#626](https://github.com/cartoway/planner-web/pull/626)
  - Routes without depot, with a single visit, are now counted as active routes [#626](https://github.com/cartoway/planner-web/pull/626)
  - Move route metrics from Routes to RouteData
  - CSV export no longer writes empty strings for empty fields
  - Transmit waiting time to Optimizer-API
  - Reintroduce `drive_time`, `wait_time`, and other time fields on planning and route data headers (enabled from user preferences). Distinguish total working time from total route time
  - Improve performance on planning edit and sidebar rendering
  - Refresh the route selector after planning updates
  - Merge router profile and router into a single select
  - Improve performance when switching the vehicle usage set on a planning (reduce N+1 queries on vehicle associations and deliverable units)
  - Devcontainer:
    - Test environment now uses a dedicated database (`planner-test`)
    - Expose the web service port on the host
  - Planning ref must be unique per customer (model validation and database index)

  ### Fixed
  - Rest stop validation uses the default `rest_start` value for comparison [#626](https://github.com/cartoway/planner-web/pull/626)
  - Place the rest on the driving leg and keep it inside the rest time window when the next stop arrival does not fit
  - Fix the geocoder control closing unexpectedly
  - Expose missing fields for stops in the API
  - Bulk destination import could display the wrong line number on error when multiple batches were processed
  - Coerce float fields according to locale (CSV import and API) and filter space-like characters
  - Fix user email delivery on edge cases
  - Display driving time seconds in trace popups
  - nil `planning_data_offset` where not using config value
  - Round router trace travel times to the nearest second to align with optimizer/matrix

## V108.2.3
  ### Changed
  - Destinations list: bulk delete now sends selected IDs in the request body instead of encoding them in the URL [#100218c](https://github.com/cartoway/planner-web/commit/100218c453bdabfc395c4f7f727e271139b5250a)

## V108.2.2
  ### Changed
  - Improve data preloads for destination import [#632](https://github.com/cartoway/planner-web/pull/632)
  - Improve Tags intersection operation when importing new destinations [#632](https://github.com/cartoway/planner-web/pull/632)
  - Save geocoding results by batch [#632](https://github.com/cartoway/planner-web/pull/632)

  ### Fixed
  - Missing route timings when updating existing plannings with new stops [#632](https://github.com/cartoway/planner-web/pull/632)
  - Visit ref was hidden [#632](https://github.com/cartoway/planner-web/pull/632)

## V108.2.1
  ### Fixed
  - StaleUpdate on destination import with existing planning [#625](https://github.com/cartoway/planner-web/pull/625)

## V108.2.0
  ### Added
  - User: Add an option to display routes without polylines by default [#613](https://github.com/cartoway/planner-web/pull/613)
  - API: Delete operation by_tags on `Destination`, `Visit` and `Planning`. It destroys the objects having all the tags provided [#615](https://github.com/cartoway/planner-web/pull/615)
  - Add a quick toggle button on `ActiveInactiveDragDrop` module [#613](https://github.com/cartoway/planner-web/pull/613)

  ### Changed
  - Devcontainer:
    - Use separated docker-compose for qr-shortener and superset [#613](https://github.com/cartoway/planner-web/pull/617)
    - Add support for loading PostgreSQL dumps in `docker/dumps/load-dump.sh` [#613](https://github.com/cartoway/planner-web/pull/613)
  - Improve planning CSV export performance [#617](https://github.com/cartoway/planner-web/pull/617)
  - Disable automatic reference generation by robot agent [#51d37bf](https://github.com/cartoway/planner-web/commit/51d37bf1f269dde1db70ccf39a078970548ec4b2) & [#616](https://github.com/cartoway/planner-web/pull/616)

  ### Fixed
  - Ensure imported customer dump is attached to the current reseller [#617](https://github.com/cartoway/planner-web/pull/617)
  - Fix map drift on planning reload [#611](https://github.com/cartoway/planner-web/pull/611)
  - Fix return on previous page throug `back=true` and browser back [#611](https://github.com/cartoway/planner-web/pull/611)
  - Display custom columns in Destination template [#5c27df8](https://github.com/cartoway/planner-web/commit/5c27df869deb391ea15d7c7d2ffda790cdd01f89)
  - Redirect to root when unauthenticated with `csv` and `excel` format [#617](https://github.com/cartoway/planner-web/pull/617)
  - Fix `store_start` with `start_service_time` on route display [#621](https://github.com/cartoway/planner-web/pull/621)
  - Ensure `driver_token` uniqueness [#621](https://github.com/cartoway/planner-web/pull/621)

## V108.1.0
  ### Added
  - Support SSO: Microsoft Entra [#599](https://github.com/cartoway/planner-web/pull/599)
  - Initialize Superset at Docker image startup [#578](https://github.com/cartoway/planner-web/pull/578)
  - Mobile: Introduce Stores [#598](https://github.com/cartoway/planner-web/pull/598)
  - Add `custom_attributes` into Vehicle form [#598](https://github.com/cartoway/planner-web/pull/598)
  - Planning: Display Store status [#603](https://github.com/cartoway/planner-web/pull/603)
  - Add missing Dockerfile for Devcontainer [#604](https://github.com/cartoway/planner-web/pull/604)
  - Export Stops and Stores into CSV planning and routes files [#606](https://github.com/cartoway/planner-web/pull/606) & [#608](https://github.com/cartoway/planner-web/pull/608)

  ### Changed
  - Bump `nokogiri` version to 1.18.10 [#600](https://github.com/cartoway/planner-web/pull/600)
  - Force DeliverableUnits to have a label [#606](https://github.com/cartoway/planner-web/pull/606)
  - Bump `rack` version to v2.2.22 [#610](https://github.com/cartoway/planner-web/pull/610)
  - Improve performances of Destination import in update [#609](https://github.com/cartoway/planner-web/pull/609)

  ### Fixed
  - API: successive Destination#multiple_delete calls might delete all the destinations [#608](https://github.com/cartoway/planner-web/pull/608)
  - Automatic insertion with no depots no longer stick the inserted stop to the first/last position [#614](https://github.com/cartoway/planner-web/pull/614)

  ### Removed
  - Remove the dependency to `amoeba` for duplication [#581](https://github.com/cartoway/planner-web/pull/581)

## V108.0.0
  ### Added
  - Introduce `store_reloads` to represent the reloads at store within routes instead of stores directly [#509](https://github.com/cartoway/planner-web/pull/509)
  - Extract route information from planning and routes and put it into `route_data`. Moreover, it is as well held by `StopStore` to represent sub routes. The routes have a `start_route_data` and `stop_route_data`. [#530](https://github.com/cartoway/planner-web/pull/530)
  - Sub routes might be displayed or hidden individually [#538](https://github.com/cartoway/planner-web/pull/538)
  - `start_route_data` and StopStore `route_data` hold quantities of the associated sub routes [#555](https://github.com/cartoway/planner-web/pull/555)
  - Introduce `store_reload_duration` to customer as default value for StoreReloads [#561](https://github.com/cartoway/planner-web/pull/561)
  - Admin: Introduce the parameter `optimization_dicho_minimum_service_size` transmitted to [Optimizer-API](github.com/cartoway/optimizer-api) [#586](https://github.com/cartoway/planner-web/pull/586)
  - Transmit more context with sentry alerts [#592](https://github.com/cartoway/planner-web/pull/592)

  ### Changed
  - `store_reloads` keyword within destination import is changed from `store` to `reload` [#529](https://github.com/cartoway/planner-web/pull/529)
  - Use browser colorpicker for sub routes [#541](https://github.com/cartoway/planner-web/pull/541)
  - Add extra information in route selector: number of stops, alerts or number of sub routes [#543](https://github.com/cartoway/planner-web/pull/543)
  - Dissociate CustomAttributes from Stops and associate to StopVisit and StopStore [#556](https://github.com/cartoway/planner-web/pull/556)
  - Emphasize Stores on Plannings [#564](https://github.com/cartoway/planner-web/pull/564)
  - Speedup planning display [#571](https://github.com/cartoway/planner-web/pull/571)
  - Speedup move operation [#573](https://github.com/cartoway/planner-web/pull/573)
  - Dynamically show/hide route traces from route selector [#584](https://github.com/cartoway/planner-web/pull/584)

  ### Fixed
  - Align Quantity display for planning and sub routes to show quantities to deliver and collect within the route [#563](https://github.com/cartoway/planner-web/pull/563)
  - Display `geocoding_accuracy` in Destination#index in each case [#566](https://github.com/cartoway/planner-web/pull/566)
  - Fix "Stop not found" error in StopController [#580](https://github.com/cartoway/planner-web/pull/580)
  - Fix unreachable stops on automatic insertion [#580](https://github.com/cartoway/planner-web/pull/580)
  - Some FontAwesome icons were missing from the whitelist [#582](https://github.com/cartoway/planner-web/pull/582)
  - Store ref is now displayed in planning stop popups [#591](https://github.com/cartoway/planner-web/pull/591)
  - Tags were not recognized using "ref:X" syntax in some endpoints [#593](https://github.com/cartoway/planner-web/pull/593)
  - Selecting back Unaffected route correctly compute quantities on move stop modal [#595](https://github.com/cartoway/planner-web/pull/595)

## V107.2.2
  ### Changed
  - Create a `planning` through API no longer require a `vehicle_usage_id` [#547](https://github.com/cartoway/planner-web/pull/547)
  ### Fixed
  - No longer raise a Stale Update while updating a planning with tags [#546](https://github.com/cartoway/planner-web/pull/546)
  - Add few visits on a planning should not update the `planning.tag_ids` associated only due to this subset [#545](https://github.com/cartoway/planner-web/pull/545)

## V107.2.1
  ### Changed
  - Favor already assigned stops in route optimization with insertion [#535](https://github.com/cartoway/planner-web/pull/535)

  ### Fixed
  - Filter customer tags on PUT destinations [#535](https://github.com/cartoway/planner-web/pull/535)
  - Fields `tags` and `tag_ids` are cumulative on destinations for PUT destinations [#535](https://github.com/cartoway/planner-web/pull/535)
  - Replace invalid characters in CSV files [#527](https://github.com/cartoway/planner-web/pull/527)

## V107.2.0
  ### Added
  - Expose `departure` on route API endpoint [#514](https://github.com/cartoway/planner-web/pull/514) && [#519](https://github.com/cartoway/planner-web/pull/519)

  ### Changed
  - Optimization with partial pre-affectation now use all the available vehicles [#517](https://github.com/cartoway/planner-web/pull/517) & [#518](https://github.com/cartoway/planner-web/pull/518)
  - Bump `rails_performance` from custom_branch to 1.6.0 [#521](https://github.com/cartoway/planner-web/pull/521)
  - Put admin tools `delayed_job_web` and `rails_performance` within iframe to ease the navigation [#522](https://github.com/cartoway/planner-web/pull/522) & [#523](https://github.com/cartoway/planner-web/pull/523)

  ### Fixed
  - Sanitize the ref mathching to avoid injection [#515](https://github.com/cartoway/planner-web/pull/515) & [516](https://github.com/cartoway/planner-web/pull/516)
   - `active_inactive_drag_drop` now consider the hiddenInputSelector name to create inputs [#524](https://github.com/cartoway/planner-web/pull/515) & [516](https://github.com/cartoway/planner-web/pull/524)

## V107.1.1
  ### Fixed
  - Extend insensitive `ref` fields to more API endpoints [#513](https://github.com/cartoway/planner-web/pull/513)

## V107.1.0
  ### Added
  - Extract geojsons from `Route` model into the new `RouteGeojson` model [#501](https://github.com/cartoway/planner-web/pull/501)
  - `Tags` might be defined using `ref` as the other refs in API [#508](https://github.com/cartoway/planner-web/pull/508)
  - `ref` fields are now case insensitive [#510](https://github.com/cartoway/planner-web/pull/510)

  ### Changed
  - Avoid unnecessary scoping in `automatic_insert` API call [#494](https://github.com/cartoway/planner-web/pull/494)
  - Improve `visits/moves` performances [#494](https://github.com/cartoway/planner-web/pull/494)
  - Skip healthcheck in rails_performance monitoring [#494](https://github.com/cartoway/planner-web/pull/494)
  - Use a temporary custom branch of rails_performance to show API calls without response [#498](https://github.com/cartoway/planner-web/pull/498)

  ### Removed
  - Remove Leaflet-responsive-popup from dependencies [#492](https://github.com/cartoway/planner-web/pull/492)
  - Remove SimplifyJob and DelayedJobManager as the simplify process is now done on the router side [#501](https://github.com/cartoway/planner-web/pull/501)

  ### Fixed
  - Single routes are now able again to send email to drivers [#492](https://github.com/cartoway/planner-web/pull/492)
  - `automatic_insert` with a unreachable destination was failing [#500](https://github.com/cartoway/planner-web/pull/500)
  - `customer` update was erasing pre-existing `advanced_options` [#503](https://github.com/cartoway/planner-web/pull/503)
  - Lasso now consider `markerClusters` [#506](https://github.com/cartoway/planner-web/pull/506)
  - If the router mode is unavailable the `Planning#create` fails no more [#505](https://github.com/cartoway/planner-web/pull/505)

## V107.0.0
  ### Added
  - Customer: Allow to order and filter the solvers to use [#422](https://github.com/cartoway/planner-web/pull/422)
  - Planning: Introduce a lasso to select multiple stops on the fly [#424](https://github.com/cartoway/planner-web/pull/424)
  - OptimizerJob
    - Stores the solver used and the ones skipped (with reasons) on the job info [#422](https://github.com/cartoway/planner-web/pull/422)
    - Stores problem details [#470](https://github.com/cartoway/planner-web/pull/470)
  - Introduce a short delay before SimplifyGeojsonTracksJob [#447](https://github.com/cartoway/planner-web/pull/447)
  - Connect pickup and deliveries quantities to equivalent feature in Optimizer-API [#453](https://github.com/cartoway/planner-web/pull/453)

  ### Changed
  - Export: Rework visually the columns selector [#422](https://github.com/cartoway/planner-web/pull/422)
  - Rework of the automatic insert method [#423](https://github.com/cartoway/planner-web/pull/423)
  - Bump turbolinks [#431](https://github.com/cartoway/planner-web/pull/431)
  - Bump rails_performance from 1.4.1 to 1.5.1 to fix a memory leak [#460](https://github.com/cartoway/planner-web/pull/460)
  - Bump leaflet from 1.0.3 et 1.9.1 and bump dependencies [#450](https://github.com/cartoway/planner-web/pull/450)
  - Routes:
    - Add stores to scopes [#435](https://github.com/cartoway/planner-web/pull/435)
    - Ensure compute_saved! is in a transaction [#435](https://github.com/cartoway/planner-web/pull/435)
  - Update rubocop rules [#440](https://github.com/cartoway/planner-web/pull/440)
  - Use activerecord-import for Planning#create [#444](https://github.com/cartoway/planner-web/pull/444)
  - Move stop and lasso now use a common modal feature [#455](https://github.com/cartoway/planner-web/pull/455) & [#461](https://github.com/cartoway/planner-web/pull/461)
  - Update the default favicon [#467](https://github.com/cartoway/planner-web/pull/467)
  - Introduce `DecimalAttr` on revenue to limit the number of decimals [#475](https://github.com/cartoway/planner-web/pull/475)
  - Introduce Geoman to handle zoning & introduce snapping [#450](https://github.com/cartoway/planner-web/pull/450)

  ### Removed
  - Remove Iconv from dependencies [#457](https://github.com/cartoway/planner-web/pull/457)
  - Remove Leaflet.Draw from dependencies [#450](https://github.com/cartoway/planner-web/pull/450)

  ### Fixed
  - StopStore
    - create and destroy [#464](https://github.com/cartoway/planner-web/pull/464)
    - Planning import was ignoring multiple references to a single Store [#473](https://github.com/cartoway/planner-web/pull/473)
  - Zone destroy [#467](https://github.com/cartoway/planner-web/pull/467)
  - Display tag field on destination and visit forms even if none is existing [#476](https://github.com/cartoway/planner-web/pull/476)
  - Export `destination.duration` in routes csv [#477](https://github.com/cartoway/planner-web/pull/477)
  - alerts on `tags` and `deliverable_units` [#478](https://github.com/cartoway/planner-web/pull/478) & [#479](https://github.com/cartoway/planner-web/pull/479) & [#481](https://github.com/cartoway/planner-web/pull/481)
  - Optimizer skills collect [#480](https://github.com/cartoway/planner-web/pull/480)
  - Avoid context reload during `move_stop` [#482](https://github.com/cartoway/planner-web/pull/482)

## V106.0.0
  ### Added
  - Destinations: Add a duration by destination [#361](https://github.com/cartoway/planner-web/pull/361)
  - Visits
    - Custom attributes are available in forms and displayed in plan stop pop-over [#338](https://github.com/cartoway/planner-web/pull/338)
  - Customers: Admin have access to the `cost_fixed` transmitted during route optimization [#374](https://github.com/cartoway/planner-web/pull/374)
  - Planning:
    - Routes: Allows to force the start time [#370](https://github.com/cartoway/planner-web/pull/370)
    - Stops:
      - Display the current load at each route step [#387](https://github.com/cartoway/planner-web/pull/387)
      - Add an alert for unfulfilled tag skills [#419](https://github.com/cartoway/planner-web/pull/419)
  - API V100 - Expose Stops custom_attributes [#443](https://github.com/cartoway/planner-web/pull/443)
  - Introduce StopStore : it materializes a stop performed at a store during a route [#418](https://github.com/cartoway/planner-web/pull/418)

  ### Changed
  - Bump `babel` to 7.23.2 [#330](https://github.com/cartoway/planner-web/pull/330)
  - Hide irrelevant logs in `rails_performance` [#331](https://github.com/cartoway/planner-web/pull/331)
  - Plannings: disable refresh button during compute [#378](https://github.com/cartoway/planner-web/pull/378)
  - Reseller: Invalidate reseller cache on change [#371](https://github.com/cartoway/planner-web/pull/371)
  - Route optimization:
    - service time is now considered in working shift [#335](https://github.com/cartoway/planner-web/pull/335)
    - Max delay is now always displayed in the modal [#388](https://github.com/cartoway/planner-web/pull/388)
  - Routes: Improve compute performances [#345](https://github.com/cartoway/planner-web/pull/345)
  - Grape API: Response logging disabled [#381](https://github.com/cartoway/planner-web/pull/381)
  - Destinations:
    - Set stops as outdated on coordinates change [#390](https://github.com/cartoway/planner-web/pull/390)
    - Improve performance of API destination delete endpoint [#446](https://github.com/cartoway/planner-web/pull/446)
  - Customers: Cache `destinations`, `plannings`, `vehicles` and `visits` count [#391](https://github.com/cartoway/planner-web/pull/391)
  - Change quantity representation from a single value into two value the quantity collected (pickups) and the quantity delivered (deliveries) [#408](https://github.com/cartoway/planner-web/pull/408)

  ### Removed
  - The option `enable_multi_visits` is removed, having multi visits is standard. Letting access to both destination and visit references simultaneously [#375](https://github.com/cartoway/planner-web/pull/375)

  ### Fixed
  - Fix menu accordion ovelapping [#369](https://github.com/cartoway/planner-web/pull/369)
  - Device services now returns a http code 408 when anavailable [#370](https://github.com/cartoway/planner-web/pull/370)
  - Route color reset correctly update stop popup "send_to_route" color [#381](https://github.com/cartoway/planner-web/pull/381)
  - Customers: Validates name length [#384](https://github.com/cartoway/planner-web/pull/384)
  - Plannings: Reintroduce Stops visit index [#386](https://github.com/cartoway/planner-web/pull/386)
  - Fix vehicle url on welcome page [#389](https://github.com/cartoway/planner-web/pull/389)

## V105.0.0
  ### Added
  - Mobile
    - Introduce asynchronous status update when offline [#272](https://github.com/cartoway/planner-web/pull/272) & [#274](https://github.com/cartoway/planner-web/pull/274) & [#275](https://github.com/cartoway/planner-web/pull/275)
    - Allow to send stops to another route [#274](https://github.com/cartoway/planner-web/pull/274)
    - Shorten URL to acess routes [#280](https://github.com/cartoway/planner-web/pull/280) & [#288](https://github.com/cartoway/planner-web/pull/288)
  - Planning
    - Display route costs and revenue [#264](https://github.com/cartoway/planner-web/pull/264) & [#270](https://github.com/cartoway/planner-web/pull/270)
    - Add the possibility to send the route to drivers using an SMS [#269](https://github.com/cartoway/planner-web/pull/269)
  - Reseller
    - Introduce SMS Partner as SMS provider [#283](https://github.com/cartoway/planner-web/pull/283)
    - Allow to switch between SMS providers [#283](https://github.com/cartoway/planner-web/pull/283)
  - Zoning
    - Activate geocoding search [#250](https://github.com/cartoway/planner-web/pull/250)
    - Add color selector [#255](https://github.com/cartoway/planner-web/pull/255) & [#263](https://github.com/cartoway/planner-web/pull/263)
    - Center the view on a zone [#253](https://github.com/cartoway/planner-web/pull/253) & [#257](https://github.com/cartoway/planner-web/pull/257)
  - Vehicles
    - Add default fuel type and fuel consumption [#262](https://github.com/cartoway/planner-web/pull/262)
  - Allow max delay for optimization [#281](https://github.com/cartoway/planner-web/pull/281)
  - Welcome page now contains a summary of the customer data [#306](https://github.com/cartoway/planner-web/pull/306) & [#311](https://github.com/cartoway/planner-web/pull/311) & [#312](https://github.com/cartoway/planner-web/pull/312)

  ### Changed
  - Planning: Duplication adds current DateTime to the reference [#301](https://github.com/cartoway/planner-web/pull/301)
  - Route: Reduce db usage & improve Douglas Peucker algorithm performances during compute [#290](https://github.com/cartoway/planner-web/pull/290)
  - Space route name in route filter selector [#251](https://github.com/cartoway/planner-web/pull/251)
  - Update logo [#265](https://github.com/cartoway/planner-web/pull/265)
  - Update API documentation [#266](https://github.com/cartoway/planner-web/pull/266)
  - Balance default optimization costs [#267](https://github.com/cartoway/planner-web/pull/267) & [#284]((https://github.com/cartoway/planner-web/pull/284))
  - Unbranding [#261](https://github.com/cartoway/planner-web/pull/261) & [#272](https://github.com/cartoway/planner-web/pull/272)
  - Automatically launch db setup or migrate on docker service startup [#295](https://github.com/cartoway/planner-web/pull/295)
  - Update user's export preferences from localStorage to db storage [#292](https://github.com/cartoway/planner-web/pull/292)
  - Customer validations use `.count` instead of `.length` to reduce computation time [#319](https://github.com/cartoway/planner-web/pull/319)
  - `candidate_insert` now preloads data before route method `compute`

  ### Fixed
  - Fix how empty lines are skip from CSV on import [#252](https://github.com/cartoway/planner-web/pull/252)
  - Permute the order of inputs for vehicle usage form (option toll and option low emission) [#256](https://github.com/cartoway/planner-web/pull/256)
  - Map on route print now displays correctly [#259](https://github.com/cartoway/planner-web/pull/259)
  - Zones
    - Correctly count elements during creation and edition [#268](https://github.com/cartoway/planner-web/pull/268) & [#282](https://github.com/cartoway/planner-web/pull/282)
    - Generate zones from a planning was missing deliverable units [#300](https://github.com/cartoway/planner-web/pull/300)
  - Clear logs in test environment [#272](https://github.com/cartoway/planner-web/pull/272)
  - Help center link now displays correctly [#296](https://github.com/cartoway/planner-web/pull/296)
  - Destination and Visit
    - tags were duplicated on import update [#305](https://github.com/cartoway/planner-web/pull/305)
    - API documentation now correctly displays the two alternative to import tags. Directly with a list of ids (through `tag_ids`) or with a list of strings (through `tags`) [#337](https://github.com/cartoway/planner-web/pull/337)
  - Api-Web Planning callback button were breaking the panel structure [#305](https://github.com/cartoway/planner-web/pull/305)
  - Customer duplication now correctly transfer custom quantity related import headers [#323](https://github.com/cartoway/planner-web/pull/323)

  ### Removed
  - Customer parameters `optimization_stop_soft_upper_bound` and `optimization_vehicle_soft_upper_bound` are replaced by the combination of `enable_optimization_soft_upper_bound` with respectively `stop_max_upper_bound` and `vehicle_max_upper_bound` [#336](https://github.com/cartoway/planner-web/pull/336)

## V104.2.0
  ### Changed
  - Destination
    - Import: The route and vehicle columns should be consistent, otherwise an error is raised [#242](https://github.com/cartoway/planner-web/pull/242)
    - Import: Allows to update a single route in a pre-existing plan [#242](https://github.com/cartoway/planner-web/pull/242)
  ### Fixed
  - Planning: `candidate_insert` was failing if no route is available [#246](https://github.com/cartoway/planner-web/pull/246)

## V104.1.0
  ### Added
  - API: Add option `exclusion' to filter routes applied on Destination candidate_insert [#228](https://github.com/cartoway/planner-web/pull/228)
  - Destination: Validate ref uniqueness from API endpoints, nested visits are validated too [#211](https://github.com/cartoway/planner-web/pull/211)
  - Misc: Add `rails_performance` gem to monitor performances [#227](https://github.com/cartoway/planner-web/pull/227)

  ### Removed
  - `skip_callback` was not thread safe [#214](https://github.com/cartoway/planner-web/pull/214)

## V104.0.0
  ### Added
  - API:
    - Allow commas for float fields [#205](https://github.com/cartoway/planner-web/pull/205)
    - Capture sentry from API [#209](https://github.com/cartoway/planner-web/pull/209)
  - Planning:
    - Add router name to vehicle selector [#202](https://github.com/cartoway/planner-web/pull/202)
    - Display unassigned using a continuous loading on scroll method using Pagy [#217](https://github.com/cartoway/planner-web/pull/217)
    - Introduce the route selector [#217](https://github.com/cartoway/planner-web/pull/217)
    - Allow to hide route polylines [#217](https://github.com/cartoway/planner-web/pull/217)
    - Center the view on a route [#217](https://github.com/cartoway/planner-web/pull/217)
  - Destination: Allow commas for float columns during import [#203](https://github.com/cartoway/planner-web/pull/203) & [#208](https://github.com/cartoway/planner-web/pull/208)
  - Device: Set a 2s timeout for StgTelematics[#209](https://github.com/cartoway/planner-web/pull/209)
  - Zoning:
    - Simplify polygons geometries [#207](https://github.com/cartoway/planner-web/pull/207)
    - Destroy unconsistent polygons [#210](https://github.com/cartoway/planner-web/pull/210)
    - Confirmation on zone delete [#217](https://github.com/cartoway/planner-web/pull/217)

  ### Changed
  - Allow rails to use fallback in case of missing assets [#196](https://github.com/cartoway/planner-web/pull/196)
  - Rails 6 shares callbacks across threads [#197](https://github.com/cartoway/planner-web/pull/197)
  - Setup cookies with same site policy [#201](https://github.com/cartoway/planner-web/pull/201)
  - Set max zoom to 19 [#204](https://github.com/cartoway/planner-web/pull/204)
  - Bump Ruby version to 3.1.4 [#217](https://github.com/cartoway/planner-web/pull/217)
  - Touch routes and plannings while updating routes to reset cache (with some exceptions) [#217](https://github.com/cartoway/planner-web/pull/217)
  - Bump select2 version to 4.0.13
  - Planning:
   - Stop counter now uses a cache [#207](https://github.com/cartoway/planner-web/pull/207)
   - Use erb and haml view files instead of Mustache templates for main planning components [#217](https://github.com/cartoway/planner-web/pull/217)
   - Load and update the planning by fragment using .js.erb [#217](https://github.com/cartoway/planner-web/pull/217)
   - Freeze modified and loading routes [#217](https://github.com/cartoway/planner-web/pull/217)
   - set_stops now requires a hash {route_id: [stops_ids]} to be applied [#221](https://github.com/cartoway/planner-web/pull/221)
  - Store: use `find_in_batches` within geocoder job [#205](https://github.com/cartoway/planner-web/pull/205)
  - Zoning:
    - Improve loading performances [#199](https://github.com/cartoway/planner-web/pull/199)
    - Increase zone border weight & Change edit marker style [#207](https://github.com/cartoway/planner-web/pull/207)
    - Load using id order by default [#217](https://github.com/cartoway/planner-web/pull/217)

  ### Fixed
  - Api-web:  Remove blank header bar [#201](https://github.com/cartoway/planner-web/pull/201)
  - Route: Avoid unexpected stops reloading during creation [#200](https://github.com/cartoway/planner-web/pull/200)
  - Destination
    - Import: New quantities columns are immediatly usable [#203](https://github.com/cartoway/planner-web/pull/203)
    - Import: Cumulative lines with tags were failing [#203](https://github.com/cartoway/planner-web/pull/203) & [#208](https://github.com/cartoway/planner-web/pull/208)
    - Controller: edit params indirectly [#205](https://github.com/cartoway/planner-web/pull/205)
  - Planning: Selectors are no more resizing on click [#202](https://github.com/cartoway/planner-web/pull/202)
  - RoutesLayers: fix `with_geojson` option [#217](https://github.com/cartoway/planner-web/pull/217)
  - Vehicle Usage: _form was unrechable with an active device [#205](https://github.com/cartoway/planner-web/pull/205)

