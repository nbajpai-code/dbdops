###############################################################################
# modules/vertica/outputs.tf
#
# Outputs from the DX NetOps Vertica EC2 cluster module.
# Used by Ansible dynamic inventory and DX NetOps connection configs.
###############################################################################

output "node_instance_ids" {
  description = "List of EC2 instance IDs for all Vertica cluster nodes."
  value       = aws_instance.vertica_node[*].id
}

output "node_private_ips" {
  description = <<-EOT
    List of private IP addresses for Vertica nodes.
    Used in:
    - Ansible inventory for cluster setup
    - Vertica admintools -t node_map configuration
    - DX NetOps Flow collector JDBC connection (use load balancer IP in prod)
  EOT
  value = aws_instance.vertica_node[*].private_ip
}

output "node_private_dns" {
  description = "List of private DNS names for Vertica nodes."
  value       = aws_instance.vertica_node[*].private_dns
}

output "primary_node_ip" {
  description = "Private IP of the first Vertica node (initiator for cluster setup)."
  value       = aws_instance.vertica_node[0].private_ip
}

output "security_group_id" {
  description = "ID of the Vertica cluster security group."
  value       = aws_security_group.vertica.id
}

output "iam_role_arn" {
  description = "ARN of the IAM role attached to Vertica nodes."
  value       = aws_iam_role.vertica.arn
}

output "iam_instance_profile_name" {
  description = "Name of the IAM instance profile (needed if adding nodes post-provisioning)."
  value       = aws_iam_instance_profile.vertica.name
}

output "placement_group_id" {
  description = "ID of the EC2 placement group used for cluster networking."
  value       = aws_placement_group.vertica.id
}

output "data_volume_ids" {
  description = "List of EBS data volume IDs attached to each Vertica node."
  value       = aws_ebs_volume.vertica_data[*].id
}

output "catalog_volume_ids" {
  description = "List of EBS catalog volume IDs attached to each Vertica node."
  value       = aws_ebs_volume.vertica_catalog[*].id
}

output "vertica_jdbc_url" {
  description = "Example JDBC URL for DX NetOps Flow collector to connect to Vertica cluster."
  value       = "jdbc:vertica://${aws_instance.vertica_node[0].private_ip}:5433/netops_flow"
}

output "ansible_inventory_snippet" {
  description = "Ansible inventory snippet generated from Vertica node IPs. Paste into inventory/prod.ini."
  value = join("\n", concat(
    ["[vertica_nodes]"],
    [for i, ip in aws_instance.vertica_node[*].private_ip :
      "vertica-node${i + 1} ansible_host=${ip} vertica_node_index=${i + 1}"
    ],
    [""],
    ["[vertica_primary]"],
    ["vertica-node1 ansible_host=${aws_instance.vertica_node[0].private_ip}"]
  ))
}

output "node_count" {
  description = "Number of Vertica nodes in the cluster."
  value       = length(aws_instance.vertica_node)
}
