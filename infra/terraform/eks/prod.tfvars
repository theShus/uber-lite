env                 = "prod"
node_capacity_type  = "ON_DEMAND"
node_instance_types = ["t4g.large"]
node_count          = 3             # one node per AZ: Kafka's brokers are pinned to their volumes' AZs (20.5)
