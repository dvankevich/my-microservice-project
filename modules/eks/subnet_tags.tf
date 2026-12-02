# aws_ec2_tag на підмережах, якими вже керує aws_subnet, дає вічний plan:
# батьківський ресурс і окремий тег розходяться, refresh знімає aws_ec2_tag зі state.
# Теги kubernetes.io тепер стоять на aws_subnet у модулі vpc.
# destroy = false не викликає DeleteTags, тож теги на підмережах лишаються.
removed {
  from = aws_ec2_tag.public_elb

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_ec2_tag.public_cluster

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_ec2_tag.private_internal_elb

  lifecycle {
    destroy = false
  }
}
