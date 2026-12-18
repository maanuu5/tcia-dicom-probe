defmodule TciaDicomProbe.WebServer do
  @moduledoc """
  Lightweight Plug + Bandit web dashboard for inspecting TCIA DICOM probe
  manifests, filtering series metadata, and reviewing `:dicom` audit quirks.
  """

  use Plug.Router

  alias TciaDicomProbe.{ManifestExporter, Scanner}

  plug(Plug.Parsers, parsers: [:urlencoded, :json], json_decoder: Jason)
  plug(:match)
  plug(:dispatch)

  @doc """
  Starts the Bandit HTTP server serving the probe dashboard.
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) do
    port = Keyword.get(opts, :port, 4040)
    Bandit.start_link(plug: __MODULE__, port: port, ip: {0, 0, 0, 0})
  end

  get "/" do
    input_dir = Application.get_env(:tcia_dicom_probe, :input_dir, "data")
    out_dir = Application.get_env(:tcia_dicom_probe, :out_dir, "output")

    case Scanner.scan_directory(input_dir) do
      {:ok, scan} ->
        ManifestExporter.export_all(scan, out_dir)

        conn
        |> put_resp_content_type("text/html")
        |> send_resp(200, render_dashboard(scan))

      {:error, reason} ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(500, "Failed to scan #{input_dir}: #{inspect(reason)}")
    end
  end

  get "/api/probe" do
    input_dir = Application.get_env(:tcia_dicom_probe, :input_dir, "data")
    params = conn.query_params

    opts = [
      modality: blank_to_nil(params["modality"]),
      collection: blank_to_nil(params["collection"]),
      body_part: blank_to_nil(params["body_part"]),
      query: blank_to_nil(params["query"])
    ]

    case Scanner.scan_directory(input_dir, opts) do
      {:ok, scan} ->
        payload = %{
          summary: scan.summary,
          throughput: scan.throughput,
          filters: scan.filters,
          studies: scan.studies,
          series: scan.series,
          audit: scan.audit
        }

        conn
        |> put_resp_content_type("application/json")
        |> send_resp(200, Jason.encode!(payload))

      {:error, reason} ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(500, Jason.encode!(%{error: inspect(reason)}))
    end
  end

  get "/api/manifest.json" do
    serve_output_file(conn, "series_manifest.json", "application/json")
  end

  get "/api/manifest.csv" do
    serve_output_file(conn, "series_manifest.csv", "text/csv")
  end

  get "/api/audit.json" do
    serve_output_file(conn, "audit_report.json", "application/json")
  end

  match _ do
    send_resp(conn, 404, "Not found")
  end

  defp serve_output_file(conn, filename, content_type) do
    out_dir = Application.get_env(:tcia_dicom_probe, :out_dir, "output")
    path = Path.join(out_dir, filename)

    case File.read(path) do
      {:ok, body} ->
        conn
        |> put_resp_content_type(content_type)
        |> send_resp(200, body)

      {:error, _} ->
        send_resp(conn, 404, "File not found: #{filename}")
    end
  end

  defp dicom_version, do: Application.spec(:dicom, :vsn) |> to_string()

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(val), do: String.trim(val)

  @doc false
  def render_dashboard(scan) do
    initial_json =
      Jason.encode!(%{
        summary: scan.summary,
        throughput: scan.throughput,
        series: scan.series,
        studies: scan.studies,
        audit: scan.audit
      })

    """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
      <title>TCIA DICOM Probe Dashboard</title>
      <style>
        :root {
          --bg: #0b1120;
          --panel: #111827;
          --panel-alt: #1e293b;
          --border: #334155;
          --text: #e2e8f0;
          --muted: #94a3b8;
          --accent: #38bdf8;
          --ok: #22c55e;
          --warn: #f59e0b;
          --err: #ef4444;
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          font-family: ui-sans-serif, system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
          background: var(--bg);
          color: var(--text);
          line-height: 1.5;
        }
        .container { max-width: 1200px; margin: 0 auto; padding: 24px; }
        header {
          display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center;
          gap: 16px; margin-bottom: 24px; border-bottom: 1px solid var(--border); padding-bottom: 16px;
        }
        h1 { margin: 0; font-size: 1.5rem; }
        .subtitle { color: var(--muted); font-size: 0.9rem; margin-top: 4px; }
        .actions { display: flex; gap: 8px; flex-wrap: wrap; }
        .btn {
          background: var(--panel-alt); color: var(--text); border: 1px solid var(--border);
          padding: 8px 12px; border-radius: 8px; text-decoration: none; font-size: 0.85rem; cursor: pointer;
        }
        .btn:hover { border-color: var(--accent); color: var(--accent); }
        .btn-primary { background: #0284c7; border-color: #0284c7; color: #fff; }
        .btn-primary:hover { background: #0369a1; color: #fff; }
        .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; margin-bottom: 24px; }
        .card { background: var(--panel); border: 1px solid var(--border); border-radius: 10px; padding: 14px 16px; }
        .card .label { color: var(--muted); font-size: 0.78rem; text-transform: uppercase; letter-spacing: 0.04em; }
        .card .value { font-size: 1.45rem; font-weight: 700; margin-top: 4px; }
        .filters {
          display: flex; flex-wrap: wrap; gap: 10px; align-items: center;
          background: var(--panel); border: 1px solid var(--border); border-radius: 10px;
          padding: 14px; margin-bottom: 20px;
        }
        select, input {
          background: var(--bg); color: var(--text); border: 1px solid var(--border);
          padding: 8px 10px; border-radius: 8px; font-size: 0.9rem;
        }
        input { flex: 1; min-width: 200px; }
        section { background: var(--panel); border: 1px solid var(--border); border-radius: 10px; padding: 16px; margin-bottom: 20px; overflow-x: auto; }
        h2 { margin: 0 0 12px 0; font-size: 1.1rem; }
        table { width: 100%; border-collapse: collapse; font-size: 0.88rem; }
        th, td { text-align: left; padding: 10px 12px; border-bottom: 1px solid var(--border); vertical-align: top; }
        th { color: var(--muted); font-weight: 600; font-size: 0.8rem; text-transform: uppercase; }
        code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 0.82rem; color: #bae6fd; }
        .pill { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 0.75rem; font-weight: 600; }
        .pill-ok { background: rgba(34,197,94,0.16); color: var(--ok); }
        .pill-warn { background: rgba(245,158,11,0.16); color: var(--warn); }
        .pill-err { background: rgba(239,68,68,0.16); color: var(--err); }
      </style>
    </head>
    <body>
      <div class="container">
        <header>
          <div>
            <h1>TCIA DICOM Probe (<code>:dicom #{dicom_version()}</code>)</h1>
            <div class="subtitle">KathiraveluLab/DIA GSoC Code Challenge &mdash; Metadata Querying, Series Manifests &amp; Parser Audit</div>
          </div>
          <div class="actions">
            <a class="btn" href="/api/manifest.json" download>Download JSON</a>
            <a class="btn" href="/api/manifest.csv" download>Download CSV</a>
            <a class="btn" href="/api/audit.json" download>Audit JSON</a>
            <button class="btn btn-primary" onclick="runFilter()">Re-scan Data</button>
          </div>
        </header>

        <div class="cards" id="cards"></div>

        <div class="filters">
          <select id="modalityFilter" onchange="runFilter()">
            <option value="">All Modalities</option>
          </select>
          <select id="collectionFilter" onchange="runFilter()">
            <option value="">All Collections</option>
          </select>
          <input id="queryInput" type="text" placeholder="Search description, body part, SOP class, manufacturer..." oninput="debouncedFilter()" />
          <button class="btn" onclick="resetFilters()">Reset</button>
        </div>

        <section>
          <h2>Grouped Series Manifest</h2>
          <table>
            <thead>
              <tr>
                <th>Collection</th>
                <th>Modality</th>
                <th>Files</th>
                <th>Transfer Syntax</th>
                <th>Dimensions</th>
                <th>Charset</th>
                <th>Series Description &amp; UID</th>
              </tr>
            </thead>
            <tbody id="seriesBody"></tbody>
          </table>
        </section>

        <section>
          <h2><code>:dicom #{dicom_version()}</code> Edge Cases &amp; Audit Quirks</h2>
          <table>
            <thead>
              <tr>
                <th>Quirk Type</th>
                <th>Affected Files</th>
                <th>Observed Details</th>
              </tr>
            </thead>
            <tbody id="quirksBody"></tbody>
          </table>
        </section>
      </div>

      <script>
        const INITIAL = #{initial_json};
        let timer = null;

        function populateFilterOptions(data) {
          const modSel = document.getElementById('modalityFilter');
          const colSel = document.getElementById('collectionFilter');
          const modalities = [...new Set(data.series.map(s => s.modality))].sort();
          const collections = [...new Set(data.series.map(s => s.collection))].sort();

          modalities.forEach(m => {
            const opt = document.createElement('option');
            opt.value = m; opt.textContent = m;
            modSel.appendChild(opt);
          });
          collections.forEach(c => {
            const opt = document.createElement('option');
            opt.value = c; opt.textContent = c;
            colSel.appendChild(opt);
          });
        }

        function esc(str) {
          return String(str ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
        }

        function render(data) {
          const s = data.summary;
          const tp = data.throughput;
          const mb = (s.total_bytes / 1048576).toFixed(2);

          document.getElementById('cards').innerHTML = [
            ['Files Discovered', `${s.total_files_discovered} (${mb} MB)`],
            ['Header Parsed OK', `${s.parsed_ok_count} / ${s.total_files_discovered}`],
            ['Matched Series', `${s.matched_series_count} (${s.matched_instance_count} files)`],
            ['Header Speed', `${tp.header_files_per_sec} files/s (${tp.header_parse_ms} ms)`],
            ['Full Parse Speed', `${tp.full_files_per_sec} files/s (${tp.full_parse_ms} ms)`],
            ['Fallback / De-ID OK', `${data.audit.recovery_and_deidentification.stream_fallback_recovered} rec / ${data.audit.recovery_and_deidentification.deidentify_ok} OK`]
          ].map(([k, v]) => `<div class="card"><div class="label">${esc(k)}</div><div class="value">${esc(v)}</div></div>`).join('');

          const seriesHtml = data.series.map(row => {
            const dims = row.rows && row.columns ? `${row.rows}x${row.columns} (${row.max_frames}f)` : `N/A (${row.max_frames}f)`;
            const ts = row.transfer_syntax_names.join(', ');
            const cs = row.specific_character_sets.length ? row.specific_character_sets.join(', ') : '(omitted / ASCII)';
            const pillClass = row.compressed ? 'pill-warn' : 'pill-ok';
            return `<tr>
              <td>${esc(row.collection)}</td>
              <td><span class="pill ${pillClass}">${esc(row.modality)}</span></td>
              <td>${row.instance_count}</td>
              <td>${esc(ts)}<br><code>${esc(row.transfer_syntax_uids.join(', '))}</code></td>
              <td>${esc(dims)}</td>
              <td>${esc(cs)}</td>
              <td>${esc(row.series_description || '(none)')}<br><code>${esc(row.series_instance_uid)}</code></td>
            </tr>`;
          }).join('') || '<tr><td colspan="7">No matching series.</td></tr>';
          document.getElementById('seriesBody').innerHTML = seriesHtml;

          const quirksHtml = (data.audit.quirks || []).map(q => {
            const cls = q.type === 'full_parse_failure' ? 'pill-err' : 'pill-warn';
            return `<tr>
              <td><span class="pill ${cls}">${esc(q.type)}</span></td>
              <td>${q.count}</td>
              <td>${q.sample_details.map(d => `<div><code>${esc(d)}</code></div>`).join('')}</td>
            </tr>`;
          }).join('') || '<tr><td colspan="3">No quirks detected.</td></tr>';
          document.getElementById('quirksBody').innerHTML = quirksHtml;
        }

        async function runFilter() {
          const params = new URLSearchParams();
          const mod = document.getElementById('modalityFilter').value;
          const col = document.getElementById('collectionFilter').value;
          const q = document.getElementById('queryInput').value;
          if (mod) params.set('modality', mod);
          if (col) params.set('collection', col);
          if (q) params.set('query', q);
          const res = await fetch('/api/probe?' + params.toString());
          const data = await res.json();
          render(data);
        }

        function debouncedFilter() {
          clearTimeout(timer);
          timer = setTimeout(runFilter, 180);
        }

        function resetFilters() {
          document.getElementById('modalityFilter').value = '';
          document.getElementById('collectionFilter').value = '';
          document.getElementById('queryInput').value = '';
          runFilter();
        }

        populateFilterOptions(INITIAL);
        render(INITIAL);
      </script>
    </body>
    </html>
    """
  end
end
