INSERT INTO public.nexus3d_device_api_rate_limit_concurrency_probe(allowed)
SELECT public.consume_nexus3d_device_api_rate_limit(
  '12121212-1212-4121-8121-121212121212',
  'presence',
  5,
  3600
);
