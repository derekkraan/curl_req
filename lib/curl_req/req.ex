defmodule CurlReq.Req do
  @moduledoc """
  Implements the `CurlReq.Request` behaviour for a `Req.Request` struct
  """

  @behaviour CurlReq.Request

  @impl CurlReq.Request
  @spec decode(Req.Request.t()) :: CurlReq.Request.t()
  def decode(%Req.Request{} = req, _opts \\ []) do
    request =
      %CurlReq.Request{}
      |> CurlReq.Request.put_user_agent(:req)
      |> put_header(req)
      |> CurlReq.Request.put_auth(req.options[:auth])
      |> CurlReq.Request.put_redirect(req.options[:redirect])
      # `compressed: false` must not discard an accept-encoding header set by hand
      |> CurlReq.Request.put_compression(req.options[:compressed] || nil)
      |> CurlReq.Request.put_body(req.body)
      |> CurlReq.Request.put_url(req.url)
      |> CurlReq.Request.put_method(req.method)

    request =
      case req.options[:connect_options] do
        nil ->
          request

        connect_options ->
          userinfo =
            case Keyword.get(connect_options, :proxy_headers) do
              [{"proxy-authorization", "Basic " <> encoded_userinfo}] ->
                case Base.decode64(encoded_userinfo) do
                  {:ok, userinfo} -> userinfo
                  _ -> encoded_userinfo
                end

              _ ->
                nil
            end

          request =
            case Keyword.get(connect_options, :protocols) do
              nil ->
                request

              protocols ->
                mapped_protos =
                  for proto <- protocols do
                    case proto do
                      :http1 -> [:http1_0, :http1_1]
                      :http2 -> [:http2]
                    end
                  end

                CurlReq.Request.put_protocols(request, List.flatten(mapped_protos))
            end

          request =
            with transport_opts <- Keyword.get(connect_options, :transport_opts, []),
                 :verify_none <- Keyword.get(transport_opts, :verify) do
              CurlReq.Request.put_insecure(request, true)
            else
              _ -> request
            end

          case Keyword.get(connect_options, :proxy) do
            {scheme, host, port, _} ->
              CurlReq.Request.put_proxy(request, %URI{
                scheme: Atom.to_string(scheme),
                host: host,
                port: port,
                userinfo: userinfo
              })

            _ ->
              request
          end
      end

    request
  end

  defp put_header(%CurlReq.Request{} = request, %Req.Request{} = req) do
    for {key, val} <- req.headers, reduce: request do
      request -> CurlReq.Request.put_header(request, key, val)
    end
  end

  @impl CurlReq.Request
  @spec encode(CurlReq.Request.t()) :: Req.Request.t()
  def encode(%CurlReq.Request{} = request, _opts \\ []) do
    req =
      Req.new()
      |> Req.merge(url: request.url)
      |> Req.merge(method: request.method)

    req =
      case request.user_agent do
        :req -> req
        :curl -> req
        other -> Req.Request.put_header(req, "user-agent", other)
      end

    req =
      if not is_nil(request.body) do
        case request.encoding do
          :raw ->
            Req.merge(req, body: request.body)

          :form ->
            req
            |> Req.Request.register_options([:form])
            |> Req.Request.prepend_request_steps(encode_body: &Req.Steps.encode_body/1)
            |> Req.merge(form: request.body)

          :json ->
            req
            |> Req.Request.register_options([:json])
            |> Req.Request.prepend_request_steps(encode_body: &Req.Steps.encode_body/1)
            |> Req.merge(json: request.body)
        end
      else
        req
      end

    # `Req.new/0` already comes with the steps for these options
    req =
      case request.auth do
        :none -> req
        auth -> Req.merge(req, auth: auth)
      end

    req =
      Req.merge(req,
        compressed: request.compression != :none,
        redirect: request.redirect != false
      )

    req =
      for {key, values} <- request.headers, value <- List.wrap(values), reduce: req do
        req -> Req.Request.put_header(req, key, value)
      end

    cookies =
      request.cookies
      |> Enum.map(fn {key, val} ->
        "#{key}=#{val}"
      end)
      |> Enum.join("; ")

    req = if request.cookies != %{}, do: Req.Request.put_header(req, "cookie", cookies), else: req

    proxy =
      if request.proxy do
        %URI{scheme: scheme, host: host, port: port} = request.proxy_url

        [
          proxy: {String.to_existing_atom(scheme), host, port, []}
        ]
      else
        []
      end

    proxy_auth =
      case request.proxy_auth do
        {:basic, userinfo} ->
          [
            proxy_headers: [
              {"proxy-authorization", "Basic " <> Base.encode64(userinfo)}
            ]
          ]

        _ ->
          []
      end

    protocols =
      request.protocols
      |> Enum.map(fn
        :http1_0 -> :http1
        :http1_1 -> :http1
        :http2 -> :http2
      end)
      |> Enum.uniq()

    protocols =
      if protocols == [:http1] do
        # do not set default values
        []
      else
        [protocols: protocols]
      end

    transport_opts =
      if request.insecure do
        [transport_opts: [verify: :verify_none]]
      else
        []
      end

    connect_options =
      []
      |> Keyword.merge(proxy)
      |> Keyword.merge(proxy_auth)
      |> Keyword.merge(transport_opts)
      |> Keyword.merge(protocols)

    req =
      if connect_options != [] do
        req
        |> Req.Request.register_options([
          :connect_options
        ])
        |> Req.merge(connect_options: connect_options)
      else
        req
      end

    req
  end
end
